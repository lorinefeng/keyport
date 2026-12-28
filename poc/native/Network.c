#include "Bridge.h"
#include <arpa/inet.h>
#include <curl/curl.h>
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

static pthread_once_t curl_once = PTHREAD_ONCE_INIT;
static CURLcode curl_setup_status = CURLE_FAILED_INIT;

static void setup_curl(void) {
    curl_setup_status = curl_global_init(CURL_GLOBAL_DEFAULT);
}

struct buffer {
    unsigned char *data;
    size_t size, limit;
    CURL *curl;
    void *context;
    kp_stream_receiver receiver;
    const char *media_type;
    kp_response_metadata *metadata;
    int disposition_seen, headers_finished;
    int etag_seen, range_seen, range_valid;
    const kp_media_options *media;
    uint64_t last_data;
    long idle_seconds;
};
int kp_private_ipv4(unsigned int a) {
    return (a >> 24) == 127 || (a >> 24) == 10 || (a >> 20) == 0xac1 ||
           (a >> 16) == 0xc0a8 || ((a >> 22) == 0x191 && a != 0x64646464);
}
int kp_tailscale_ipv4(unsigned int a) {
    return a >= 0x64400000 && a <= 0x647fffff;
}
int kp_tailscale_ipv6(const unsigned char *a) {
    static const unsigned char prefix[6] = {0xfd,0x7a,0x11,0x5c,0xa1,0xe0};
    return a && !memcmp(a,prefix,sizeof(prefix));
}
struct endpoint_target { struct in_addr v4; struct in6_addr v6; unsigned short port; int family; };
static curl_socket_t dial(void *target, curlsocktype kind, struct curl_sockaddr *addr) {
    (void)kind;
    const struct endpoint_target *bound = target;
    unsigned short port = bound ? bound->port : 443;
    int literal = bound && bound->family;
    if (literal && addr->family != bound->family) return CURL_SOCKET_BAD;
    if (addr->family == AF_INET) {
        if (addr->addrlen < sizeof(struct sockaddr_in)) return CURL_SOCKET_BAD;
        const struct sockaddr_in *peer = (const struct sockaddr_in *)&addr->addr;
        if (ntohs(peer->sin_port) != port) return CURL_SOCKET_BAD;
        if (literal ? peer->sin_addr.s_addr != bound->v4.s_addr :
            !(kp_public_ipv4(ntohl(peer->sin_addr.s_addr)) ||
              kp_tailscale_ipv4(ntohl(peer->sin_addr.s_addr)))) return CURL_SOCKET_BAD;
    } else if (addr->family == AF_INET6) {
        if (addr->addrlen < sizeof(struct sockaddr_in6)) return CURL_SOCKET_BAD;
        const struct sockaddr_in6 *peer = (const struct sockaddr_in6 *)&addr->addr;
        if (ntohs(peer->sin6_port) != port) return CURL_SOCKET_BAD;
        if (literal ? memcmp(&peer->sin6_addr, &bound->v6, sizeof(bound->v6)) :
            !(kp_public_ipv6(peer->sin6_addr.s6_addr) ||
              kp_tailscale_ipv6(peer->sin6_addr.s6_addr))) return CURL_SOCKET_BAD;
    } else return CURL_SOCKET_BAD;
    return socket(addr->family, addr->socktype, addr->protocol);
}
static int same_type(const char *type, size_t length, const char *expected) {
    return length == strlen(expected) && !strncasecmp(type, expected, length);
}

static int json_type(const char *type, size_t length) {
    return same_type(type,length,"application/json") ||
           (length > 17 && !strncasecmp(type,"application/",12) && !strncasecmp(type + length - 5,"+json",5));
}

static const char *known_media_type(const char *type, size_t length) {
    const char *types[] = {"audio/mpeg","audio/wav","audio/mp4","video/mp4","video/quicktime",
                           "image/png","image/jpeg","image/webp","image/gif","model/gltf-binary",
                           "application/zip","application/octet-stream"};
    for (size_t i = 0; i < sizeof(types) / sizeof(types[0]); i++) {
        if (same_type(type,length,types[i])) return types[i];
    }
    if (same_type(type,length,"audio/mp3") || same_type(type,length,"audio/x-mp3") ||
        same_type(type,length,"audio/x-mpeg")) return "audio/mpeg";
    if (same_type(type,length,"audio/x-wav") || same_type(type,length,"audio/wave") ||
        same_type(type,length,"audio/vnd.wave")) return "audio/wav";
    if (same_type(type,length,"audio/x-m4a")) return "audio/mp4";
    return NULL;
}

static uint64_t monotonic_ns(void) {
    return clock_gettime_nsec_np(CLOCK_MONOTONIC);
}

static int media_idle(void *ctx, curl_off_t total, curl_off_t received, curl_off_t uploaded_total, curl_off_t uploaded) {
    (void)total; (void)received; (void)uploaded_total; (void)uploaded;
    struct buffer *b = ctx;
    return monotonic_ns() - b->last_data >= (uint64_t)b->idle_seconds * 1000000000;
}

static int header_value(const char *line, size_t n, const char *key, char *out, size_t capacity, int *seen) {
    size_t start = strlen(key), end = n;
    if (n <= start || strncasecmp(line, key, start)) return 0;
    while (start < end && (line[start] == ' ' || line[start] == '\t')) start++;
    while (end > start && strchr(" \t\r\n", line[end-1]) && line[end-1]) end--;
    out[0] = 0;
    if (!*seen && end > start && end - start < capacity && !memchr(line + start, 0, end - start)) {
        memcpy(out, line + start, end - start);
        out[end - start] = 0;
    }
    *seen = 1;
    return 1;
}

static int range_number(const char **value, char separator, unsigned long long *number) {
    if (**value < '0' || **value > '9') return 0;
    char *end;
    errno = 0;
    *number = strtoull(*value, &end, 10);
    if (errno || *end != separator) return 0;
    *value = end + (separator != '\0');
    return 1;
}

static int valid_range(const char *value, const kp_media_options *options) {
    if (!options || !options->offset || strncasecmp(value, "bytes ", 6)) return 0;
    value += 6;
    unsigned long long start, end, total;
    return range_number(&value, '-', &start) && range_number(&value, '/', &end) &&
        range_number(&value, '\0', &total) && start == options->offset &&
        total == options->total && end == total - 1;
}

static size_t media_header(char *line, size_t size, size_t count, void *ctx) {
    struct buffer *b = ctx;
    size_t n = size * count;
    char *value = b->metadata->content_disposition;
    if (n >= 5 && !strncasecmp(line, "HTTP/", 5)) {
        b->headers_finished = 0;
        b->disposition_seen = 0;
        b->etag_seen = 0;
        b->range_seen = 0;
        b->range_valid = 0;
        value[0] = 0;
        b->metadata->etag[0] = 0;
    } else if (n == 2 && line[0] == '\r' && line[1] == '\n') {
        b->headers_finished = 1;
        long status = 0;
        curl_easy_getinfo(b->curl, CURLINFO_RESPONSE_CODE, &status);
        if (b->media && (status == 206 || (status >= 200 && status < 300 && b->media->offset))) {
            if (status != 206 || !b->range_valid ||
                (b->etag_seen && (!b->media->etag || strcmp(b->metadata->etag, b->media->etag)))) {
                b->metadata->range_rejected = 1;
                return 0;
            }
        }
    } else if (!b->headers_finished) {
        char range[128];
        header_value(line,n,"Content-Disposition:",value,sizeof(b->metadata->content_disposition),&b->disposition_seen);
        header_value(line,n,"ETag:",b->metadata->etag,sizeof(b->metadata->etag),&b->etag_seen);
        if (header_value(line,n,"Content-Range:",range,sizeof(range),&b->range_seen)) {
            b->range_valid = valid_range(range,b->media);
        }
    }
    return n;
}

static size_t discard(void *src, size_t size, size_t count, void *ctx) {
    (void)src; (void)ctx;
    return size * count;
}
static size_t append(void *src, size_t size, size_t count, void *ctx) {
    struct buffer *b = ctx;
    size_t n = size * count;
    if (b->idle_seconds && n) b->last_data = monotonic_ns();
    if (b->metadata) b->metadata->observed_bytes = b->size + n;
    if (n > b->limit - b->size) {
        if (b->metadata) b->metadata->limit_exceeded = 1;
        return 0;
    }
    if (b->receiver) {
        long status = 0;
        char *type = NULL;
        curl_easy_getinfo(b->curl, CURLINFO_RESPONSE_CODE, &status);
        curl_easy_getinfo(b->curl, CURLINFO_CONTENT_TYPE, &type);
        b->size += n;
        if (status < 200 || status >= 300) return n;
        size_t length = type ? strcspn(type, "; ") : 0;
        const char *known = known_media_type(type,length);
        int acceptable = !b->media_type ? same_type(type,length,"text/event-stream") :
                         !strcmp(b->media_type,"application/json") ? json_type(type,length) :
                         !strcmp(b->media_type,"application/octet-stream") ? type && length > 0 :
                         known && (!strcmp(b->media_type,"application/octet-stream") ||
                                   !strcmp(known,b->media_type) || !strcmp(known,"application/octet-stream"));
        if (!acceptable) {
            if (b->metadata) b->metadata->media_mismatch = 1;
            return 0;
        }
        return b->receiver(b->context, src, n) ? n : 0;
    }
    unsigned char *next = realloc(b->data, b->size + n + 1);
    if (!next) return 0;
    b->data = next;
    memcpy(next + b->size, src, n);
    b->size += n;
    return n;
}
static void media_diagnosis(struct buffer *b, CURLcode rc, long status) {
    kp_response_metadata *m = b->metadata;
    switch (rc) {
    case CURLE_COULDNT_RESOLVE_HOST: m->transport_phase = "dns"; m->retryable = 1; return;
    case CURLE_COULDNT_CONNECT: m->transport_phase = "connect"; m->retryable = 1; return;
    case CURLE_SSL_CONNECT_ERROR: m->transport_phase = "tls"; m->retryable = 1; return;
    case CURLE_PEER_FAILED_VERIFICATION: m->transport_phase = "tls"; return;
    default: break;
    }
    if (b->size) m->transport_phase = "body";
    else {
        double dns = 0, connected = 0, tls = 0;
        curl_easy_getinfo(b->curl,CURLINFO_NAMELOOKUP_TIME,&dns);
        curl_easy_getinfo(b->curl,CURLINFO_CONNECT_TIME,&connected);
        curl_easy_getinfo(b->curl,CURLINFO_APPCONNECT_TIME,&tls);
        char *scheme = NULL;
        curl_easy_getinfo(b->curl,CURLINFO_SCHEME,&scheme);
        m->transport_phase = status || tls || (connected && scheme && !strcasecmp(scheme,"http")) ? "first_byte" :
            connected ? "tls" : dns ? "connect" : "dns";
    }
    m->retryable = rc == CURLE_OPERATION_TIMEDOUT || rc == CURLE_ABORTED_BY_CALLBACK ||
        rc == CURLE_RECV_ERROR || rc == CURLE_SEND_ERROR || rc == CURLE_PARTIAL_FILE ||
        rc == CURLE_GOT_NOTHING || rc == CURLE_HTTP2 || rc == CURLE_HTTP2_STREAM;
}

static int transfer(const char *url, const char *header, const char *body, const char *fixture_socket, size_t limit,
                    const char *bound_ip, unsigned short bound_port, unsigned char **out, size_t *length, long *status,
                    void *context, kp_stream_receiver receiver, const char *method, size_t body_length,
                    const char *content_type, kp_response_metadata *metadata, const char *media_type, long timeout,
                    int discard_body, const kp_media_options *options) {
    if (metadata) {
        *metadata = (kp_response_metadata){.declared_bytes = -1, .transport_phase = "request"};
    }
    struct endpoint_target target = {.port = bound_port};
    if ((fixture_socket && bound_port) || (bound_ip && !bound_port) || !kp_target_query_allowed(url)) return -1;
    if (bound_ip) {
        if (inet_pton(AF_INET, bound_ip, &target.v4) == 1) {
            unsigned int ip = ntohl(target.v4.s_addr);
            if (!kp_private_ipv4(ip) && !kp_public_ipv4(ip)) return -1;
            target.family = AF_INET;
        } else if (inet_pton(AF_INET6, bound_ip, &target.v6) == 1) {
            if (!kp_private_ipv6(target.v6.s6_addr) && !kp_public_ipv6(target.v6.s6_addr)) return -1;
            target.family = AF_INET6;
        } else return -1;
    }
    if (pthread_once(&curl_once, setup_curl) != 0 || curl_setup_status != CURLE_OK) return -1;
    CURL *c = curl_easy_init();
    if (!c) return -1;
    struct buffer buf = {.limit = limit, .curl = c, .context = context, .receiver = receiver, .media_type = media_type,
                         .metadata = metadata, .media = options};
    struct curl_slist *headers = NULL;
    if (header) {
        const char *remaining = header;
        while (*remaining) {
            size_t size = strcspn(remaining, "\n");
            char *line = strndup(remaining, size);
            struct curl_slist *added = line ? curl_slist_append(headers, line) : NULL;
            free(line);
            if (!added) {
                curl_slist_free_all(headers);
                curl_easy_cleanup(c);
                return -1;
            }
            headers = added;
            remaining += size + (remaining[size] == '\n');
        }
    }
    if (body) {
        struct curl_slist *added = curl_slist_append(headers, content_type ?
            content_type : "Content-Type: application/json");
        if (!added) {
            curl_slist_free_all(headers);
            curl_easy_cleanup(c);
            return -1;
        }
        headers = added;
    }
    curl_easy_setopt(c, CURLOPT_URL, url);
    curl_easy_setopt(c, CURLOPT_PROTOCOLS, fixture_socket || bound_port ? (CURLPROTO_HTTP | CURLPROTO_HTTPS) : CURLPROTO_HTTPS);
    curl_easy_setopt(c, CURLOPT_PROXY, "");
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 0L);
    curl_easy_setopt(c, CURLOPT_NETRC, CURL_NETRC_IGNORED);
    curl_easy_setopt(c, CURLOPT_USERAGENT, "KeyPort/0.1");
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, timeout);
    if (media_type) {
        buf.idle_seconds = options && options->idle_seconds > 0 ? options->idle_seconds : 60;
        buf.last_data = monotonic_ns();
        curl_easy_setopt(c, CURLOPT_NOPROGRESS, 0L);
        curl_easy_setopt(c, CURLOPT_XFERINFOFUNCTION, media_idle);
        curl_easy_setopt(c, CURLOPT_XFERINFODATA, &buf);
        if (metadata) {
            curl_easy_setopt(c, CURLOPT_HEADERFUNCTION, media_header);
            curl_easy_setopt(c, CURLOPT_HEADERDATA, &buf);
        }
    }
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, media_type ? 25L : 8L);
    if (fixture_socket) curl_easy_setopt(c, CURLOPT_UNIX_SOCKET_PATH, fixture_socket);
    else {
        curl_easy_setopt(c, CURLOPT_OPENSOCKETFUNCTION, dial);
        curl_easy_setopt(c, CURLOPT_OPENSOCKETDATA, bound_port ? &target : NULL);
    }
    curl_easy_setopt(c, CURLOPT_HTTPHEADER, headers);
    if (body) {
        curl_easy_setopt(c, CURLOPT_POSTFIELDSIZE_LARGE, (curl_off_t)body_length);
        curl_easy_setopt(c, CURLOPT_POSTFIELDS, body);
    }
    if (method) {
        if (!strcmp(method, "HEAD")) curl_easy_setopt(c, CURLOPT_NOBODY, 1L);
        curl_easy_setopt(c, CURLOPT_CUSTOMREQUEST, method);
    }
    if (discard_body) {
        curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, discard);
    } else {
        curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, append);
        curl_easy_setopt(c, CURLOPT_WRITEDATA, &buf);
    }
    CURLcode rc = curl_easy_perform(c);
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, status);
    if (metadata) {
        if (media_type && rc != CURLE_OK) media_diagnosis(&buf, rc, *status);
        char *type = NULL;
        curl_easy_getinfo(c, CURLINFO_CONTENT_TYPE, &type);
        curl_off_t declared = -1;
        curl_easy_getinfo(c, CURLINFO_CONTENT_LENGTH_DOWNLOAD_T, &declared);
        size_t len = type ? strcspn(type, "; ") : 0;
        metadata->declared_bytes = declared;
        metadata->media_type = known_media_type(type,len);
        if (same_type(type,len,"text/plain")) metadata->format = 2;
        if (json_type(type,len)) metadata->format = 1;
    }
    curl_slist_free_all(headers);
    curl_easy_cleanup(c);
    if (out) *out = buf.data;
    if (length) *length = buf.size;
    return rc;
}
int kp_request(const char *url, const char *header, const char *body, const char *fixture_socket, size_t limit,
               const char *bound_ip, unsigned short bound_port, unsigned char **out, size_t *length, long *status) {
    return transfer(url, header, body, fixture_socket, limit, bound_ip, bound_port, out, length, status,
                    NULL, NULL, NULL, body ? strlen(body) : 0, NULL, NULL, NULL, 35L, 0, NULL);
}
int kp_http_request(const char *url, const char *header, const char *method, const unsigned char *body, size_t body_length,
                    const char *content_type, const char *bound_ip, unsigned short port, size_t limit,
                    unsigned char **out, size_t *length, long *status, kp_response_metadata *metadata) {
    return transfer(url, header, (const char *)body, NULL, limit, bound_ip, port, out, length, status,
                    NULL, NULL, method, body_length, content_type, metadata, NULL, 35L, 0, NULL);
}
int kp_probe(const char *url, const char *header, const char *bound_ip, unsigned short bound_port, long *status) {
    return transfer(url, header, NULL, NULL, 0, bound_ip, bound_port, NULL, NULL, status,
                    NULL, NULL, "GET", 0, NULL, NULL, NULL, 20L, 1, NULL);
}
int kp_stream(const char *url, const char *header, const char *body, size_t limit, const char *bound_ip, unsigned short port,
              void *context, kp_stream_receiver receiver, long *status) {
    return transfer(url, header, body, NULL, limit, bound_ip, port, NULL, NULL, status, context, receiver,
                    NULL, body ? strlen(body) : 0, NULL, NULL, NULL, 35L, 0, NULL);
}
int kp_media_request(const char *url, const char *header, const char *method, const unsigned char *body,
                     size_t body_length, const char *content_type, const char *bound_ip, unsigned short port,
                     size_t limit, const char *media_type, const kp_media_options *options,
                     void *context, kp_stream_receiver receiver, long *status,
                     kp_response_metadata *metadata) {
    return transfer(url, header, (const char *)body, NULL, limit, bound_ip, port, NULL, NULL, status,
                    context, receiver, method, body_length, content_type, metadata, media_type, 0L, 0, options);
}
