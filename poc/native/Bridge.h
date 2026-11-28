#include <sqlite3.h>
#include <stddef.h>
int kp_request(const char *url, const char *header, const char *body, const char *fixture_socket, size_t limit,
               const char *bound_ipv4, unsigned short bound_port, unsigned char **out, size_t *length, long *status);
int kp_public_ipv4(unsigned int host_order);
int kp_private_ipv4(unsigned int host_order);
