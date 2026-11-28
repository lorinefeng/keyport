#include <sqlite3.h>
#include <stddef.h>
int kp_request(const char *url, const char *header, const char *body, const char *fixture_socket, size_t limit,
               const char *bound_ip, unsigned short bound_port, unsigned char **out, size_t *length, long *status);
typedef int (*kp_stream_receiver)(void *context, const unsigned char *bytes, size_t length);
int kp_stream(const char *url, const char *header, const char *body, size_t limit, const char *bound_ip, unsigned short port,
              void *context, kp_stream_receiver receiver, long *status);
int kp_public_ipv4(unsigned int host_order);
int kp_private_ipv4(unsigned int host_order);
int kp_public_ipv6(const unsigned char *network_order);
int kp_private_ipv6(const unsigned char *network_order);
char *kp_format_header(const char *name, const char *value);
char *kp_append_auth_query(const char *url, const char *name, const char *value);
int kp_target_query_allowed(const char *url);
int kp_sensitive_name(const char *name, int query);
void kp_drop_string(char *value);
