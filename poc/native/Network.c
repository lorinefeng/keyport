#include "Bridge.h"
#include <arpa/inet.h>
#include <curl/curl.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct buffer { unsigned char *data; size_t size, limit; };
int kp_public_ipv4(unsigned int a) {
    const unsigned int first = a >> 24, second = (a >> 16) & 255;
    if (first == 0 || first == 10 || first == 127 || first >= 224) return 0;
    if (first == 100 && second >= 64 && second <= 127) return 0;
    if (first == 169 && second == 254) return 0;
    if (first == 172 && second >= 16 && second <= 31) return 0;
    if (first == 192 && (second == 168 || second == 0 || (a >> 8) == 0xc05863)) return 0;
    if (first == 198 && (second == 18 || second == 19 || (a >> 8) == 0xc63364)) return 0;
    if ((a >> 8) == 0xcb0071) return 0;
    return 1;
}
int kp_private_ipv4(unsigned int a) {
    return (a >> 24) == 127 || (a >> 24) == 10 || (a >> 20) == 0xac1 ||
           (a >> 16) == 0xc0a8 || ((a >> 22) == 0x191 && a != 0x64646464);
}
struct endpoint_target { struct in_addr address; unsigned short port; int literal; };
static curl_socket_t dial(void *target, curlsocktype kind, struct curl_sockaddr *addr) {
    (void)kind;
    if (addr->family != AF_INET) return CURL_SOCKET_BAD;
    const struct sockaddr_in *peer = (const struct sockaddr_in *)&addr->addr;
    if (target) {
        const struct endpoint_target *bound = target;
        if (ntohs(peer->sin_port) != bound->port) return CURL_SOCKET_BAD;
        if (bound->literal) {
            if (peer->sin_addr.s_addr != bound->address.s_addr) return CURL_SOCKET_BAD;
        } else if (!kp_public_ipv4(ntohl(peer->sin_addr.s_addr))) return CURL_SOCKET_BAD;
    } else if (ntohs(peer->sin_port) != 443 || !kp_public_ipv4(ntohl(peer->sin_addr.s_addr))) return CURL_SOCKET_BAD;
    return socket(addr->family, addr->socktype, addr->protocol);
}
static size_t append(void *src, size_t size, size_t count, void *ctx) {
    struct buffer *b = ctx;
    size_t n = size * count;
    if (n > b->limit - b->size) return 0;
    unsigned char *next = realloc(b->data, b->size + n + 1);
    if (!next) return 0;
    b->data = next;
    memcpy(next + b->size, src, n);
    b->size += n;
    return n;
}
int kp_request(const char *url, const char *header, const char *body, const char *fixture_socket, size_t limit,
               const char *bound_ipv4, unsigned short bound_port, unsigned char **out, size_t *length, long *status) {
    struct endpoint_target target = {.port = bound_port,.literal = bound_ipv4 != NULL};
    if ((fixture_socket && bound_port) || (bound_ipv4 && (!bound_port ||
        inet_pton(AF_INET, bound_ipv4, &target.address) != 1 ||
        !(kp_private_ipv4(ntohl(target.address.s_addr)) || kp_public_ipv4(ntohl(target.address.s_addr)))))) return -1;
    CURL *c = curl_easy_init();
    if (!c) return -1;
    struct buffer buf = {NULL, 0, limit};
    struct curl_slist *headers = NULL;
    if (header) headers = curl_slist_append(headers, header);
    if (body) headers = curl_slist_append(headers, "Content-Type: application/json");
    curl_easy_setopt(c, CURLOPT_URL, url);
    curl_easy_setopt(c, CURLOPT_PROTOCOLS, fixture_socket || bound_port ? (CURLPROTO_HTTP | CURLPROTO_HTTPS) : CURLPROTO_HTTPS);
    curl_easy_setopt(c, CURLOPT_PROXY, "");
    curl_easy_setopt(c, CURLOPT_FOLLOWLOCATION, 0L);
    curl_easy_setopt(c, CURLOPT_NETRC, CURL_NETRC_IGNORED);
    curl_easy_setopt(c, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(c, CURLOPT_TIMEOUT, 35L);
    curl_easy_setopt(c, CURLOPT_CONNECTTIMEOUT, 8L);
    if (fixture_socket) curl_easy_setopt(c, CURLOPT_UNIX_SOCKET_PATH, fixture_socket);
    else {
        curl_easy_setopt(c, CURLOPT_IPRESOLVE, CURL_IPRESOLVE_V4);
        curl_easy_setopt(c, CURLOPT_OPENSOCKETFUNCTION, dial);
        curl_easy_setopt(c, CURLOPT_OPENSOCKETDATA, bound_port ? &target : NULL);
    }
    curl_easy_setopt(c, CURLOPT_HTTPHEADER, headers);
    if (body) curl_easy_setopt(c, CURLOPT_POSTFIELDS, body);
    curl_easy_setopt(c, CURLOPT_WRITEFUNCTION, append);
    curl_easy_setopt(c, CURLOPT_WRITEDATA, &buf);
    CURLcode rc = curl_easy_perform(c);
    curl_easy_getinfo(c, CURLINFO_RESPONSE_CODE, status);
    curl_slist_free_all(headers);
    curl_easy_cleanup(c);
    *out = buf.data;
    *length = buf.size;
    return rc;
}
