/*
 * Siliconium: Call of Duty: Modern Warfare 4 (sp26-cod.exe) Dedicated ARM64
 * wineserver Network Interposer.
 *
 * Scoped strictly to MW4's private wineserver via DYLD_INSERT_LIBRARIES ONLY
 * when MW4 High-Res Textures is enabled (never loaded when off, never loaded
 * into BO6/BO7/Cold War/MW19/IW8 or the game process).
 *
 * Responsibilities:
 *   1. Dual-stack IPv4-mapped IPv6 connect fix (MW4_WS_NET_FIX=1):
 *      Wine's Winsock layer may issue connect() on an AF_INET6 socket with
 *      IPV6_V6ONLY=1 targeting an IPv4-mapped address (::ffff:a.b.c.d). On
 *      macOS XNU, connect() fails with EADDRNOTAVAIL/EINVAL unless IPV6_V6ONLY
 *      is cleared to 0 first. Clearing IPV6_V6ONLY=0 strictly on AF_INET6 +
 *      IN6_IS_ADDR_V4MAPPED addresses unblocks live ODTS without affecting
 *      native IPv6 or normal IPv4 sockets.
 *
 *   2. Unprivileged loopback proxy redirect (MW4_CDN_PROXY_PORT=1..65535):
 *      Matches ONLY the synthetic sentinel address 127.0.26.1:80 (IPv4) and
 *      ::ffff:127.0.26.1:80 (IPv4-mapped IPv6) returned by libmw4-runtime-arm64
 *      getaddrinfo() for Activision/Blizzard CDN hosts, rewriting a local copy
 *      of the sockaddr to 127.0.0.1:<proxy_port> (or ::ffff:127.0.0.1:<port>
 *      preserving AF_INET6 + clearing IPV6_V6ONLY=0). Never touches normal
 *      127.0.0.1 or non-mapped IPv6 connections.
 *
 * When both MW4_WS_NET_FIX != "1" and MW4_CDN_PROXY_PORT is unset/invalid,
 * connect() is an immediate pass-through no-op with zero per-call getenv().
 */

#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>

#if !defined(__aarch64__)
#error "mw4-wineserver-net-arm64.c requires arm64"
#endif

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

#define MW4_CDN_SENTINEL_HOST_U32 0x7f001a01U /* 127.0.26.1 */
#define MW4_CDN_SENTINEL_PORT     80U

static pthread_once_t g_init_once      = PTHREAD_ONCE_INIT;
static int            g_net_fix        = 0;
static uint16_t       g_proxy_port     = 0;
static uint16_t       g_proxy_port_net = 0;

static uint16_t parse_valid_port(const char *s)
{
    if (!s || s[0] < '1' || s[0] > '9') {
        return 0;
    }
    unsigned long val = 0;
    for (const char *p = s; *p != '\0'; p++) {
        if (*p < '0' || *p > '9') {
            return 0;
        }
        val = val * 10UL + (unsigned long)(*p - '0');
        if (val > 65535UL) {
            return 0;
        }
    }
    return (val >= 1UL && val <= 65535UL) ? (uint16_t)val : 0;
}

static void mw4_ws_net_init_once(void)
{
    const char *fix_env = getenv("MW4_WS_NET_FIX");
    if (fix_env && fix_env[0] == '1' && fix_env[1] == '\0') {
        g_net_fix = 1;
    }

    uint16_t port = parse_valid_port(getenv("MW4_CDN_PROXY_PORT"));
    if (port != 0) {
        g_proxy_port = port;
        g_proxy_port_net = htons(port);
    }
}

__attribute__((constructor))
static void mw4_ws_net_ctor(void)
{
    pthread_once(&g_init_once, mw4_ws_net_init_once);
}

static void clear_ipv6_v6only(int fd)
{
    int saved_errno = errno;
    int zero = 0;
    (void)setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &zero, (socklen_t)sizeof(zero));
    errno = saved_errno;
}

static int mw4_ws_connect(int fd, const struct sockaddr *sa, socklen_t len)
{
    pthread_once(&g_init_once, mw4_ws_net_init_once);

    if ((!g_net_fix && g_proxy_port == 0) || sa == NULL ||
        len < (socklen_t)(offsetof(struct sockaddr, sa_family) + sizeof(sa->sa_family))) {
        return connect(fd, sa, len);
    }

    if (sa->sa_family == AF_INET) {
        if (g_proxy_port != 0 && len >= (socklen_t)sizeof(struct sockaddr_in)) {
            struct sockaddr_in dst;
            memcpy(&dst, sa, sizeof(dst));
            if (dst.sin_addr.s_addr == htonl(MW4_CDN_SENTINEL_HOST_U32) &&
                ntohs(dst.sin_port) == MW4_CDN_SENTINEL_PORT) {
                dst.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
                dst.sin_port = g_proxy_port_net;
                return connect(fd, (const struct sockaddr *)&dst, (socklen_t)sizeof(dst));
            }
        }
        return connect(fd, sa, len);
    }

    if (sa->sa_family == AF_INET6 && len >= (socklen_t)sizeof(struct sockaddr_in6)) {
        struct sockaddr_in6 dst6;
        memcpy(&dst6, sa, sizeof(dst6));
        if (IN6_IS_ADDR_V4MAPPED(&dst6.sin6_addr)) {
            const uint8_t *b = dst6.sin6_addr.s6_addr;
            if (g_proxy_port != 0 &&
                b[12] == 0x7fU && b[13] == 0x00U && b[14] == 0x1aU && b[15] == 0x01U &&
                ntohs(dst6.sin6_port) == MW4_CDN_SENTINEL_PORT) {
                dst6.sin6_addr.s6_addr[12] = 0x7fU;
                dst6.sin6_addr.s6_addr[13] = 0x00U;
                dst6.sin6_addr.s6_addr[14] = 0x00U;
                dst6.sin6_addr.s6_addr[15] = 0x01U;
                dst6.sin6_port = g_proxy_port_net;
                clear_ipv6_v6only(fd);
                return connect(fd, (const struct sockaddr *)&dst6, (socklen_t)sizeof(dst6));
            }
            if (g_net_fix) {
                clear_ipv6_v6only(fd);
            }
        }
    }

    return connect(fd, sa, len);
}

DYLD_INTERPOSE(mw4_ws_connect, connect)
