#include "Bridge.h"
#include <arpa/inet.h>
#include <curl/curl.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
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
};
int kp_private_ipv4(unsigned int a) {
    return (a >> 24) == 127 || (a >> 24) == 10 || (a >> 20) == 0xac1 ||
           (a >> 16) == 0xc0a8 || ((a >> 22) == 0x191 && a != 0x64646464);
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
            !kp_public_ipv4(ntohl(peer->sin_addr.s_addr))) return CURL_SOCKET_BAD;
    } else if (addr->family == AF_INET6) {
        if (addr->addrlen < sizeof(struct sockaddr_in6)) return CURL_SOCKET_BAD;
        const struct sockaddr_in6 *peer = (const struct sockaddr_in6 *)&addr->addr;
        if (ntohs(peer->sin6_port) != port) return CURL_SOCKET_BAD;
        if (literal ? memcmp(&peer->sin6_addr, &bound->v6, sizeof(bound->v6)) :
            !kp_public_ipv6(peer->sin6_addr.s6_addr)) return CURL_SOCKET_BAD;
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
                           "image/png","image/jpeg","image/webp","image/gif","application/octet-stream"};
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

static size_t media_header(char *line, size_t size, size_t count, void *ctx) {
    struct buffer *b = ctx;
    size_t n = size * count;
    char *value = b->metadata->content_disposition;
    const char *key = "Content-Disposition:";
    const size_t key_size = strlen(key);
    if (n >= 5 && !strncasecmp(line, "HTTP/", 5)) {
        b->headers_finished = 0;
        b->disposition_seen = 0;
        value[0] = 0;
    } else if (n == 2 && line[0] == '\r' && line[1] == '\n') {
        b->headers_finished = 1;
    } else if (!b->headers_finished && n > key_size && !strncasecmp(line, key, key_size)) {
        size_t start = key_size, end = n;
        while (start < end && (line[start] == ' ' || line[start] == '\t')) start++;
        while (end > start && (line[end-1] == '\r' || line[end-1] == '\n' ||
                               line[end-1] == ' ' || line[end-1] == '\t')) end--;
        if (!b->disposition_seen && end > start && end - start < sizeof(b->metadata->content_disposition) &&
            !memchr(line + start, 0, end - start)) {
            memcpy(value, line + start, end - start);
            value[end - start] = 0;
        } else {
            value[0] = 0;
        }
        b->disposition_seen = 1;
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
                         known && (!strcmp(known,b->media_type) || !strcmp(known,"application/octet-stream"));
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
static int transfer(const char *url, const char *header, const char *body, const char *fixture_socket, size_t limit,
                    const char *bound_ip, unsigned short bound_port, unsigned char **out, size_t *length, long *status,
                    void *context, kp_stream_receiver receiver, const char *method, size_t body_length,
                    const char *content_type, kp_response_metadata *metadata, const char *media_type, long timeout,
                    int discard_body) {
    if (metadata) {
        *metadata = (kp_response_metadata){.declared_bytes = -1};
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
                         .metadata = metadata};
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
        curl_easy_setopt(c, CURLOPT_LOW_SPEED_LIMIT, 1L);
        curl_easy_setopt(c, CURLOPT_LOW_SPEED_TIME, 30L);
        if (metadata) {
            curl_easy_setopt(c, CURLOPT_HEADERFUNCTION, media_header);
            curl_easy_setopt(c, CURLOPT_HEADERDATA, &buf);
        }
    }
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 8L);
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
                    NULL, NULL, NULL, body ? strlen(body) : 0, NULL, NULL, NULL, 35L, 0);
}
int kp_http_request(const char *url, const char *header, const char *method, const unsigned char *body, size_t body_length,
                    const char *content_type, const char *bound_ip, unsigned short port, size_t limit,
                    unsigned char **out, size_t *length, long *status, kp_response_metadata *metadata) {
    return transfer(url, header, (const char *)body, NULL, limit, bound_ip, port, out, length, status,
                    NULL, NULL, method, body_length, content_type, metadata, NULL, 35L, 0);
}
int kp_probe(const char *url, const char *header, const char *bound_ip, unsigned short bound_port, long *status) {
    return transfer(url, header, NULL, NULL, 0, bound_ip, bound_port, NULL, NULL, status,
                    NULL, NULL, "GET", 0, NULL, NULL, NULL, 20L, 1);
}
int kp_stream(const char *url, const char *header, const char *body, size_t limit, const char *bound_ip, unsigned short port,
              void *context, kp_stream_receiver receiver, long *status) {
    return transfer(url, header, body, NULL, limit, bound_ip, port, NULL, NULL, status, context, receiver,
                    NULL, body ? strlen(body) : 0, NULL, NULL, NULL, 35L, 0);
}
int kp_media_request(const char *url, const char *header, const char *method, const unsigned char *body,
                     size_t body_length, const char *content_type, const char *bound_ip, unsigned short port,
                     size_t limit, const char *media_type, long timeout, void *context, kp_stream_receiver receiver, long *status,
                     kp_response_metadata *metadata) {
    return transfer(url, header, (const char *)body, NULL, limit, bound_ip, port, NULL, NULL, status,
                    context, receiver, method, body_length, content_type, metadata, media_type, timeout, 0);
}
