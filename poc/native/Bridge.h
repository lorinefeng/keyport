#include <sqlite3.h>
#include <stddef.h>
#include <stdint.h>
typedef struct {
    int format;
    int limit_exceeded;
    int media_mismatch;
    size_t observed_bytes;
    int64_t declared_bytes;
    const char *media_type;
    char content_disposition[1024];
    char etag[256];
    const char *transport_phase;
    int retryable;
    int range_rejected;
} kp_response_metadata;
typedef struct {
    size_t offset, total;
    const char *etag;
    long idle_seconds;
} kp_media_options;
int kp_request(const char *url, const char *header, const char *body, const char *fixture_socket, size_t limit,
               const char *bound_ip, unsigned short bound_port, unsigned char **out, size_t *length, long *status);
int kp_http_request(const char *url, const char *header, const char *method, const unsigned char *body, size_t body_length,
                    const char *content_type, const char *bound_ip, unsigned short port, size_t limit,
                    unsigned char **out, size_t *length, long *status, kp_response_metadata *metadata);
typedef int (*kp_stream_receiver)(void *context, const unsigned char *bytes, size_t length);
int kp_probe(const char *url, const char *header, const char *bound_ip, unsigned short bound_port, long *status);
int kp_stream(const char *url, const char *header, const char *body, size_t limit, const char *bound_ip, unsigned short port,
              void *context, kp_stream_receiver receiver, long *status);
int kp_media_request(const char *url, const char *header, const char *method, const unsigned char *body,
                     size_t body_length, const char *content_type, const char *bound_ip, unsigned short port,
                     size_t limit, const char *media_type, const kp_media_options *options,
                     void *context, kp_stream_receiver receiver, long *status,
                     kp_response_metadata *metadata);
int kp_public_ipv4(unsigned int host_order);
int kp_private_ipv4(unsigned int host_order);
int kp_public_ipv6(const unsigned char *network_order);
int kp_private_ipv6(const unsigned char *network_order);
int kp_tailscale_ipv4(unsigned int host_order);
int kp_tailscale_ipv6(const unsigned char *network_order);
char *kp_format_header(const char *name, const char *value);
char *kp_append_auth_query(const char *url, const char *name, const char *value);
int kp_target_query_allowed(const char *url);
int kp_sensitive_name(const char *name, int query);
void kp_drop_string(char *value);
