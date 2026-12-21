#!/bin/bash
# Pass the cached Wine tar.xz as $1 to also test staging on macOS 27+.
# This test never downloads, launches or installs a runtime.
set -euo pipefail
kit=$(cd "$(dirname "$0")/../kit" && pwd)
overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
helper="$kit/tools/crossarch-overlay.sh"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/sil-overlay.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/overlay"
/usr/bin/tar -xJf "$overlay" -C "$scratch/overlay"
patches="$scratch/overlay/patches"
unix=lib/wine/aarch64-unix

(cd "$scratch/overlay" && /usr/bin/shasum -a 256 --quiet --strict -c patches/deltas.sha256)
for name in dnsapi mountmgr nsiproxy ntdll opengl32 winebus winecoreaudio winevulkan ws2_32; do
  [ ! -e "$scratch/overlay/$unix/$name.so" ]
  [ "$(head -c 8 "$patches/$name.so.bsdiff")" = BSDIFF40 ]
  grep -Fq "  $unix/$name.so" "$patches/base.sha256"
  grep -Fq "  $unix/$name.so" "$patches/output.sha256"
done
/usr/bin/codesign --verify --strict "$scratch/overlay/bin/wineserver" "$scratch/overlay/$unix/"*.so

# Wave A3 hygiene & invariant gates (Inv #1, #14, #15):
# - Zero Apple GPTK / AppleDouble files in overlay tarball
if /usr/bin/tar -tJf "$overlay" | grep -Eq '(^\._|/\.|\.DS_Store|D3DMetal|CrossArchitecture|libd3dshared|d3d12|dxgi|nvngx|nvapi)'; then
  echo "Forbidden GPTK or AppleDouble entry in $overlay" >&2
  exit 1
fi
# - Sanitized USTAR tar headers: uid=0, gid=0, uname="", gname="", mtime=0, pax_headers={}
/usr/bin/python3 -I - "$overlay" <<'PY'
import sys, tarfile
with tarfile.open(sys.argv[1], "r:xz") as tf:
    members = tf.getmembers()
    assert members, "empty overlay archive"
    for m in members:
        if m.uid != 0 or m.gid != 0 or m.uname or m.gname or m.mtime != 0 or m.pax_headers:
            sys.exit(
                f"Unsanitized tar header on {m.name}: uid={m.uid} gid={m.gid} "
                f"uname={m.uname!r} gname={m.gname!r} mtime={m.mtime} pax={m.pax_headers!r}"
            )
PY
# - Verify H1, M8, M9 Codex fixes in source patches (and zero em dashes)
/usr/bin/python3 -I - "$kit/patches/crossarch" <<'PY'
from pathlib import Path
import sys
pdir = Path(sys.argv[1])
h1 = (pdir / "wine-socket-sync-send-fastpath.patch").read_text(encoding="utf-8")
m8 = (pdir / "wine-winebus-sdl-coalesce.patch").read_text(encoding="utf-8")
m9 = (pdir / "wine-coreaudio-devrate-period-timer.patch").read_text(encoding="utf-8")
for name, txt in (("H1", h1), ("M8", m8), ("M9", m9)):
    assert "\u2014" not in txt, f"Em dash found in {name} patch"
# H1: partial-progress recovery must precede normal STATUS_ALERTED / server-error exit,
# blocking retry must arm sync_fast_partial unconditionally (even on initial zero-byte EAGAIN),
# and async_send_proc must preserve partial progress on deferred errors/timeouts for sync_fast_partial
pos_rec = h1.find("if (NT_ERROR(status) && async->sent_len)")
pos_alrt = h1.find("if (status == STATUS_ALERTED)\n     {\n         status = try_send")
assert pos_rec != -1 and pos_alrt != -1 and pos_rec < pos_alrt, "H1 recovery missing or misplaced"
assert "if (status == STATUS_DEVICE_NOT_READY && async->iov_cursor < async->count)" in h1[pos_rec:pos_alrt]
assert "file_complete_async( handle, complete_options, event, NULL, NULL, io, STATUS_SUCCESS, async->sent_len )" in h1[pos_rec:pos_alrt]
assert "BOOL sync_fast_partial;" in h1, "H1: missing sync_fast_partial flag on async_send_ioctl"
assert "client_ptr_t sync_fast_iosb;" in h1, "H1: missing sync_fast_iosb field on async_send_ioctl"
assert "if (async->sync_fast_partial && async->sent_len && *status)" in h1, "H1: missing deferred recovery in async_send_proc"
assert h1.count("sync_fast_partial = FALSE;") >= 3, "H1: sync_fast_partial must be initialized to FALSE at all allocation sites"
pos_retry = h1.find("if (status == STATUS_DEVICE_NOT_READY && !nonblocking)")
assert pos_retry != -1, "H1: missing blocking retry fallback"
retry_seg = h1[pos_retry:pos_retry + 420]
assert "async->sync_fast_partial = TRUE;" in retry_seg, "H1: missing sync_fast_partial = TRUE on blocking retry fallback"
assert "if (async->sent_len)" not in retry_seg, "H1: sync_fast_partial must be armed unconditionally on blocking retry, not gated by initial sent_len"
# M8: SDL_JOYBALLMOTION must flush immediately and clear relative axes back to 0
pos_ball = m8.find("case SDL_JOYBALLMOTION:")
assert pos_ball != -1, "M8 SDL_JOYBALLMOTION hunk missing"
ball_seg = m8[pos_ball:pos_ball + 600]
assert "queue_report(impl, TRUE);" in ball_seg, "M8 ball must flush immediately"
assert "hid_device_set_rel_axis(iface, 2 * ie->ball, 0);" in ball_seg, "M8 ball xrel not cleared"
assert "hid_device_set_rel_axis(iface, 2 * ie->ball + 1, 0);" in ball_seg, "M8 ball yrel not cleared"
# M9: CoreAudio timer creation failure rolls back playing/timer_started and sets failed params->result
assert "NTSTATUS status = create_unix_thread(" in m9, "M9 must check create_unix_thread status"
assert "__atomic_store_n(&stream->playing, FALSE, __ATOMIC_RELEASE);" in m9, "M9 must roll back playing"
assert "stream->timer_started = FALSE;" in m9, "M9 must roll back timer_started"
assert "HRESULT_FROM_NT(status)" in m9, "M9 must propagate failed HRESULT"
PY
# - Compiled C fault-injection test exercising the actual patched async_send_proc,
#   sock_send_queue_remaining, and sock_send logic extracted from wine-socket-sync-send-fastpath.patch:
#   (1) short write + deferred SO_SNDTIMEO timeout, (2) short write + deferred ECONNRESET /
#   hard error (direct + STATUS_ALERTED try_send + non-overlapped sb==0), (3) short write +
#   immediate FIONBIO transition, (4) short write + tail allocation failure, plus stock async controls.
/usr/bin/python3 -I - "$kit/patches/crossarch/wine-socket-sync-send-fastpath.patch" "$scratch/h1-fault-test.c" <<'PY'
from pathlib import Path
import sys

patch_text = Path(sys.argv[1]).read_text(encoding="utf-8")
out_c = Path(sys.argv[2])

marker = "--- a/dlls/ntdll/unix/socket.c\n+++ b/dlls/ntdll/unix/socket.c\n"
pos = patch_text.find(marker)
assert pos != -1, "socket.c section missing from H1 patch"
sec = patch_text[pos + len(marker):]

hunks = []
cur = None
for line in sec.splitlines():
    if line.startswith("@@ "):
        if cur is not None:
            hunks.append(cur)
        cur = []
    elif line.startswith("--- "):
        break
    elif cur is not None:
        if line.startswith("+"):
            cur.append(line[1:])
        elif line.startswith(" "):
            cur.append(line[1:])
        elif line.startswith("-"):
            pass
        elif line == "":
            cur.append("")
if cur is not None:
    hunks.append(cur)

def find_hunk(needle):
    for h in hunks:
        joined = "\n".join(h)
        if needle in joined:
            return h
    raise AssertionError(f"Expected H1 patch hunk containing: {needle!r}")

# Extract verbatim patched bodies directly from the patch hunks
h_async = find_hunk("if (async->sync_fast_partial && async->sent_len && *status)")
h_helpers = find_hunk("static NTSTATUS sock_send_queue_remaining(")
h_ss1 = find_hunk("BOOL try_sync = sil_sock_sync_send_enabled()")
h_ss2 = find_hunk("if (status == STATUS_ALERTED && !wait_handle)")
h_ss3 = find_hunk("set_async_direct_result( &wait_handle, options, io, status, async->sent_len, FALSE );")

# Trim leading context lines of h_helpers up to sil_sock_sync_send_enabled
idx_helper_start = next(i for i, l in enumerate(h_helpers) if l.startswith("static BOOL sil_sock_sync_send_enabled"))
# Trim trailing sock_send signature line from h_helpers
idx_helper_end = next(i for i, l in enumerate(h_helpers) if l.startswith("static NTSTATUS sock_send( HANDLE handle, HANDLE event") and i > idx_helper_start + 15)
helpers_code = "\n".join(h_helpers[idx_helper_start:idx_helper_end])

# Slice h_async up to `if (async->fd != -1) close( async->fd );`
idx_async_end = next(i for i, l in enumerate(h_async) if "if (async->fd != -1) close( async->fd );" in l)
async_body = "\n".join(h_async[:idx_async_end + 1])
# h_ss1 ends at `options = reply->options;`
ss1_body = "\n".join(h_ss1)
# h_ss2 ends at `status = try_send( fd, async );`
ss2_body = "\n".join(h_ss2)
# h_ss3 runs from `if (status == STATUS_DEVICE_NOT_READY && async->sent_len && async->iov_cursor < async->count)`
# through `set_async_direct_result( &wait_handle, options, io, status, async->sent_len, FALSE );`
idx_ss3_start = next(i for i, l in enumerate(h_ss3) if "if (status == STATUS_DEVICE_NOT_READY && async->sent_len && async->iov_cursor < async->count)" in l)
idx_ss3_end = next(i for i, l in enumerate(h_ss3) if "set_async_direct_result( &wait_handle, options, io, status, async->sent_len, FALSE );" in l)
ss3_body = "\n".join(h_ss3[idx_ss3_start:idx_ss3_end + 1])

harness = f"""#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/uio.h>

typedef int BOOL;
#define TRUE 1
#define FALSE 0
typedef unsigned int UINT;
typedef unsigned int ULONG;
typedef unsigned int DWORD;
typedef uintptr_t ULONG_PTR;
typedef size_t SIZE_T;
typedef unsigned int NTSTATUS;
typedef void *HANDLE;
typedef void (*PIO_APC_ROUTINE)(void *, void *, ULONG);
typedef uint64_t client_ptr_t;

typedef struct {{
    union {{
        NTSTATUS Status;
        void *Pointer;
    }};
    ULONG_PTR Information;
}} IO_STATUS_BLOCK;

typedef struct {{
    union {{
        NTSTATUS Status;
        uint32_t Pointer;
    }};
    uint32_t Information;
}} IO_STATUS_BLOCK32;

struct WS_sockaddr {{
    unsigned short sa_family;
    char sa_data[14];
}};

typedef BOOL (*async_callback_t)(void *user, ULONG_PTR *info, unsigned int *status);

struct async_fileio {{
    async_callback_t callback;
    struct async_fileio *next;
}};

struct async_send_ioctl {{
    struct async_fileio io;
    HANDLE handle;
    struct {{
        unsigned int len;
        char buf[512];
    }} control;
    const struct WS_sockaddr *addr;
    int addr_len;
    int unix_flags;
    unsigned int sent_len;
    unsigned int count;
    unsigned int iov_cursor;
    int fd;
    BOOL sync_fast_partial;
    client_ptr_t sync_fast_iosb;
    struct iovec iov[1];
}};

#define STATUS_SUCCESS           0x00000000u
#define STATUS_ALERTED           0x00000101u
#define STATUS_PENDING           0x00000103u
#define STATUS_INVALID_HANDLE    0xc0000008u
#define STATUS_NO_MEMORY         0xc0000017u
#define STATUS_DEVICE_NOT_READY  0xc00000a3u
#define STATUS_IO_TIMEOUT        0xc00000b5u
#define STATUS_CANCELLED         0xc0000120u
#define STATUS_CONNECTION_RESET  0xc000020du
#define NT_ERROR(s) ((((unsigned int)(s)) >> 30) == 3u)

#define FILE_SYNCHRONOUS_IO_ALERT    0x00000010u
#define FILE_SYNCHRONOUS_IO_NONALERT 0x00000020u

#define SERVER_SOCKET_IO_FORCE_ASYNC 0x01u
#define SERVER_SOCKET_IO_SYSTEM      0x02u
#define SERVER_SOCKET_IO_TRY_SYNC    0x04u
#define SERVER_SOCKET_IO_CLEAR_WRITE 0x08u

#define max(a, b) ((a) > (b) ? (a) : (b))
#define TRACE(...) do {{}} while (0)
#define WARN(...)  do {{}} while (0)
#define ERR(...)   do {{}} while (0)

struct mock_async_data {{
    HANDLE handle;
    struct async_fileio *user;
    HANDLE event;
    PIO_APC_ROUTINE apc;
    void *apc_context;
    client_ptr_t iosb;
}};

struct mock_send_req {{
    unsigned int flags;
    struct mock_async_data async;
}};

struct mock_send_reply {{
    uint64_t wait;
    ULONG options;
    BOOL nonblocking;
}};

struct try_step {{
    int kind; /* 0 = write n bytes, 1 = return status */
    size_t n;
    NTSTATUS status;
}};

struct srv_step {{
    NTSTATUS status;
    uint64_t wait;
    ULONG options;
    BOOL nonblocking;
    BOOL queue_it;
}};

struct mock_env {{
    struct try_step try_steps[16];
    int try_idx, try_cnt;
    struct srv_step srv_steps[16];
    int srv_idx, srv_cnt;
    int alloc_count;
    int fail_alloc_on; /* 1-based allocation index to fail, 0 = never */
    int live_allocs;
    int live_fds;
    int clear_write_calls;
    int clear_write_reset_event;
    int afd_poll_write;
    int event_signaled;
    int direct_result_calls;
    NTSTATUS direct_result_status;
    ULONG_PTR direct_result_info;
    NTSTATUS get_unix_fd_status;
    BOOL has_queued_async;
    struct async_fileio *queued_user;
    client_ptr_t queued_iosb;
    BOOL queued_is_overlapped;
    BOOL has_rem_async;
    struct async_send_ioctl *rem_async;
    unsigned char rem_data[32768];
    size_t rem_data_len;
    unsigned char wire[32768];
    size_t wire_len;
    NTSTATUS wait_apc_status;
    NTSTATUS wait_apc_seq[8];
    int wait_apc_seq_cnt;
    BOOL run_apc_in_wait;
}} g_env;

static void env_reset(void)
{{
    memset(&g_env, 0, sizeof(g_env));
    g_env.afd_poll_write = 1;
    g_env.get_unix_fd_status = STATUS_SUCCESS;
}}

static void push_try_write(size_t n)
{{
    g_env.try_steps[g_env.try_cnt++] = (struct try_step){{ 0, n, STATUS_SUCCESS }};
}}

static void push_try_err(NTSTATUS st)
{{
    g_env.try_steps[g_env.try_cnt++] = (struct try_step){{ 1, 0, st }};
}}

static void push_srv(NTSTATUS st, uint64_t wait, ULONG options, BOOL nonblocking, BOOL queue_it)
{{
    g_env.srv_steps[g_env.srv_cnt++] = (struct srv_step){{ st, wait, options, nonblocking, queue_it }};
}}

static struct async_fileio *alloc_fileio(DWORD size, async_callback_t cb)
{{
    g_env.alloc_count++;
    if (g_env.fail_alloc_on && g_env.alloc_count == g_env.fail_alloc_on)
        return NULL;
    struct async_fileio *io = (struct async_fileio *)malloc(size);
    assert(io != NULL);
    /* Fill with non-zero poison to prove every field is explicitly initialized! */
    memset(io, 0xA5, size);
    io->callback = cb;
    io->next = NULL;
    g_env.live_allocs++;
    return io;
}}

static void release_fileio(struct async_fileio *io)
{{
    assert(g_env.live_allocs > 0);
    g_env.live_allocs--;
    free(io);
}}

static int mock_dup(int fd)
{{
    g_env.live_fds++;
    return fd + 100;
}}

static int mock_close(int fd)
{{
    assert(fd >= 100);
    assert(g_env.live_fds > 0);
    g_env.live_fds--;
    return 0;
}}

#define dup mock_dup
#define close mock_close

static BOOL is_icmp_over_dgram(int fd) {{ (void)fd; return FALSE; }}
static void sock_save_icmp_id(struct async_send_ioctl *async) {{ (void)async; }}

static client_ptr_t iosb_client_ptr(IO_STATUS_BLOCK *io)
{{
    return (client_ptr_t)(uintptr_t)io;
}}

static void set_async_iosb(client_ptr_t iosb, NTSTATUS status, ULONG_PTR info)
{{
    if (!iosb) return;
    IO_STATUS_BLOCK *io = (IO_STATUS_BLOCK *)(uintptr_t)iosb;
    io->Information = info;
    io->Status = status;
}}

static void file_complete_async(HANDLE handle, unsigned int options, HANDLE event,
                                PIO_APC_ROUTINE apc, void *apc_user,
                                IO_STATUS_BLOCK *io, NTSTATUS status, ULONG_PTR info)
{{
    (void)handle; (void)options; (void)apc; (void)apc_user;
    io->Status = status;
    io->Information = info;
    if (event) g_env.event_signaled = 1;
}}

static NTSTATUS server_get_unix_fd(HANDLE handle, unsigned int access, int *unix_fd,
                                   int *needs_close, void *type, unsigned int *options)
{{
    (void)handle; (void)access; (void)type; (void)options;
    if (g_env.get_unix_fd_status != STATUS_SUCCESS) return g_env.get_unix_fd_status;
    *unix_fd = 7;
    *needs_close = FALSE;
    return STATUS_SUCCESS;
}}

static NTSTATUS try_send(int fd, struct async_send_ioctl *async)
{{
    (void)fd;
    assert(g_env.try_idx < g_env.try_cnt);
    struct try_step step = g_env.try_steps[g_env.try_idx++];
    if (step.kind == 1)
        return step.status;
    size_t left = step.n;
    while (left > 0 && async->iov_cursor < async->count)
    {{
        struct iovec *v = &async->iov[async->iov_cursor];
        size_t take = left < v->iov_len ? left : v->iov_len;
        assert(g_env.wire_len + take <= sizeof(g_env.wire));
        memcpy(g_env.wire + g_env.wire_len, v->iov_base, take);
        g_env.wire_len += take;
        async->sent_len += (unsigned int)take;
        v->iov_base = (char *)v->iov_base + take;
        v->iov_len -= take;
        left -= take;
        if (v->iov_len == 0)
            async->iov_cursor++;
    }}
    if (async->iov_cursor < async->count)
        return STATUS_DEVICE_NOT_READY;
    return STATUS_SUCCESS;
}}

static struct mock_async_data server_async(HANDLE handle, struct async_fileio *user, HANDLE event,
                                           PIO_APC_ROUTINE apc, void *apc_context, client_ptr_t iosb)
{{
    return (struct mock_async_data){{ handle, user, event, apc, apc_context, iosb }};
}}

static HANDLE wine_server_ptr_handle(uint64_t h) {{ return (HANDLE)(uintptr_t)h; }}

static NTSTATUS mock_wine_server_call(struct mock_send_req *req, struct mock_send_reply *reply)
{{
    memset(reply, 0, sizeof(*reply));
    if (req->flags & SERVER_SOCKET_IO_CLEAR_WRITE)
    {{
        g_env.clear_write_calls++;
        g_env.afd_poll_write = 0;
        if (req->async.event) g_env.clear_write_reset_event++;
        return STATUS_SUCCESS;
    }}
    if (req->flags & SERVER_SOCKET_IO_SYSTEM)
    {{
        /* Background tail queue from sock_send_queue_remaining */
        struct async_send_ioctl *rem = (struct async_send_ioctl *)req->async.user;
        g_env.has_rem_async = TRUE;
        g_env.rem_async = rem;
        assert(rem->count == 1 && rem->iov[0].iov_len <= sizeof(g_env.rem_data));
        memcpy(g_env.rem_data, rem->iov[0].iov_base, rem->iov[0].iov_len);
        g_env.rem_data_len = rem->iov[0].iov_len;
        assert(rem->sync_fast_partial == FALSE);
        assert(rem->sync_fast_iosb == 0);
        return STATUS_PENDING;
    }}
    assert(g_env.srv_idx < g_env.srv_cnt);
    struct srv_step st = g_env.srv_steps[g_env.srv_idx++];
    reply->wait = st.wait;
    reply->options = st.options;
    reply->nonblocking = st.nonblocking;
    if (st.queue_it)
    {{
        g_env.has_queued_async = TRUE;
        g_env.queued_user = req->async.user;
        g_env.queued_iosb = req->async.iosb;
        g_env.queued_is_overlapped = !(st.options & (FILE_SYNCHRONOUS_IO_ALERT | FILE_SYNCHRONOUS_IO_NONALERT));
    }}
    return st.status;
}}

static void set_async_direct_result(HANDLE *async_handle, unsigned int options, IO_STATUS_BLOCK *io,
                                    NTSTATUS status, ULONG_PTR info, BOOL mark_pending)
{{
    (void)options; (void)mark_pending;
    assert(*async_handle != NULL);
    g_env.direct_result_calls++;
    g_env.direct_result_status = status;
    g_env.direct_result_info = info;
    if (!NT_ERROR(status) && status != STATUS_PENDING)
    {{
        io->Status = status;
        io->Information = info;
        g_env.event_signaled = 1;
    }}
    if (status != STATUS_PENDING)
        *async_handle = NULL;
}}

/* Faithful mirror of server/async.c:242 + dlls/ntdll/unix/server.c:406-422 */
static BOOL mock_deliver_apc(NTSTATUS apc_status, NTSTATUS *final_status, ULONG_PTR *final_info)
{{
    assert(g_env.has_queued_async && g_env.queued_user != NULL);
    unsigned int status = apc_status;
    ULONG_PTR info = 0;
    client_ptr_t sb = (NT_ERROR(apc_status) && !g_env.queued_is_overlapped) ? 0 : g_env.queued_iosb;
    BOOL done = g_env.queued_user->callback(g_env.queued_user, &info, &status);
    if (done)
    {{
        g_env.has_queued_async = FALSE;
        g_env.queued_user = NULL;
        set_async_iosb(sb, status, info);
        g_env.event_signaled = 1;
        *final_status = status;
        *final_info = info;
    }}
    return done;
}}

static NTSTATUS wait_async(HANDLE handle, BOOL alertable)
{{
    (void)handle; (void)alertable;
    if (g_env.wait_apc_seq_cnt > 0)
    {{
        NTSTATUS st = STATUS_PENDING;
        ULONG_PTR info = 0;
        BOOL done = FALSE;
        for (int i = 0; i < g_env.wait_apc_seq_cnt; ++i)
        {{
            done = mock_deliver_apc(g_env.wait_apc_seq[i], &st, &info);
            if (i + 1 < g_env.wait_apc_seq_cnt)
                assert(done == FALSE);
            else
                assert(done == TRUE);
        }}
        return st;
    }}
    if (g_env.run_apc_in_wait)
    {{
        NTSTATUS st = STATUS_PENDING;
        ULONG_PTR info = 0;
        BOOL done = mock_deliver_apc(g_env.wait_apc_status, &st, &info);
        assert(done == TRUE);
        return st;
    }}
    return STATUS_PENDING;
}}

#define SERVER_START_REQ(name) do {{ struct mock_send_req _req_obj; struct mock_send_reply _rep_obj; struct mock_send_req *req = &_req_obj; struct mock_send_reply *reply = &_rep_obj; memset(req, 0, sizeof(*req)); (void)reply;
#define wine_server_call(r) mock_wine_server_call((r), reply)
#define SERVER_END_REQ }} while (0)

/* === Verbatim extracted patched functions from wine-socket-sync-send-fastpath.patch === */
static BOOL async_send_proc( void *user, ULONG_PTR *info, unsigned int *status )
{{
    struct async_send_ioctl *async = user;
    int fd, needs_close;

    TRACE( "%#x\\n", *status );

{async_body}
    release_fileio( &async->io );
    return TRUE;
}}

{helpers_code}

static NTSTATUS sock_send( HANDLE handle, HANDLE event, PIO_APC_ROUTINE apc, void *apc_user,
                           IO_STATUS_BLOCK *io, int fd, struct async_send_ioctl *async, unsigned int server_flags )
{{
{ss1_body}
        nonblocking = reply->nonblocking;
    }}
    SERVER_END_REQ;

    assert(status == STATUS_ALERTED || status == STATUS_PENDING || NT_ERROR(status));

{ss2_body}
        if (status == STATUS_DEVICE_NOT_READY && ((server_flags & SERVER_SOCKET_IO_FORCE_ASYNC) || !nonblocking))
            status = STATUS_PENDING;

{ss3_body}
    }}

    if (status != STATUS_PENDING)
    {{
        if (async->fd != -1) close( async->fd );
        release_fileio( &async->io );
    }}

    if (wait_handle) status = wait_async( wait_handle, options & FILE_SYNCHRONOUS_IO_ALERT );
    return status;
}}

static struct async_send_ioctl *make_send(HANDLE h, void *buf, size_t len)
{{
    struct async_send_ioctl *a = (struct async_send_ioctl *)alloc_fileio(
        (DWORD)offsetof(struct async_send_ioctl, iov[1]), async_send_proc);
    assert(a != NULL);
    a->handle = h;
    a->fd = -1;
    a->count = 1;
    a->iov[0].iov_base = buf;
    a->iov[0].iov_len = len;
    a->unix_flags = 0;
    a->addr = NULL;
    a->addr_len = 0;
    a->iov_cursor = 0;
    a->sent_len = 0;
    a->sync_fast_partial = FALSE;
    a->sync_fast_iosb = 0;
    a->control.len = 0;
    return a;
}}

static void cleanup_rem_async(void)
{{
    if (g_env.has_rem_async)
    {{
        struct async_send_ioctl *rem = g_env.rem_async;
        g_env.has_rem_async = FALSE;
        g_env.rem_async = NULL;
        if (rem->fd != -1) close(rem->fd);
        release_fileio(&rem->io);
    }}
}}

/* Mirror of dlls/ws2_32/socket.c WS2_sendto completion check */
static int ws2_eval(NTSTATUS st, const IO_STATUS_BLOCK *io, ULONG *out_bytes)
{{
    if (st == STATUS_PENDING) st = io->Status;
    if (!st && out_bytes) *out_bytes = (ULONG)io->Information;
    return st ? -1 : 0;
}}

int main(void)
{{
    unsigned char payload[16384];
    for (size_t i = 0; i < sizeof(payload); ++i) payload[i] = (unsigned char)((i * 31u + 7u) & 0xffu);
    HANDLE sock_h = (HANDLE)(uintptr_t)0x120;
    HANDLE ev_h   = (HANDLE)(uintptr_t)0x240;
    int passed = 0;

    /* 1. Short write + deferred SO_SNDTIMEO timeout (overlapped blocking socket) */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);       /* 1-RTT fast-path auth */
        push_try_write(4096);                                /* partial prefix */
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);         /* fallback queued onto write_q */
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING && g_env.has_queued_async);
        NTSTATUS fin_st = 0xdeadbeef;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_IO_TIMEOUT, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0);
        assert(fin_st == STATUS_SUCCESS && fin_info == 4096);
        assert(io.Status == STATUS_SUCCESS && io.Information == 4096 && sent == 4096);
        assert(g_env.clear_write_calls == 1 && g_env.afd_poll_write == 0);
        assert(g_env.wire_len == 4096 && memcmp(g_env.wire, payload, 4096) == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 1b. Short write + STATUS_ALERTED additional partial write + deferred SO_SNDTIMEO */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        push_try_write(2048); /* second partial chunk on STATUS_ALERTED */
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING);
        NTSTATUS fin_st = 0;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == FALSE); /* keeps waiting */
        assert(g_env.has_queued_async && g_env.live_allocs == 1);
        assert(mock_deliver_apc(STATUS_IO_TIMEOUT, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 6144);
        assert(io.Status == STATUS_SUCCESS && io.Information == 6144);
        assert(g_env.wire_len == 6144 && memcmp(g_env.wire, payload, 6144) == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 1c. Initial zero-byte EAGAIN -> queued STATUS_PENDING -> STATUS_ALERTED partial write -> deferred SO_SNDTIMEO */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);       /* 1-RTT fast-path auth */
        push_try_err(STATUS_DEVICE_NOT_READY);               /* initial zero-byte EAGAIN */
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);         /* blocking fallback queued onto write_q */
        push_try_write(4096);                                /* later STATUS_ALERTED partial write */
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING && g_env.has_queued_async && g_env.wire_len == 0);
        NTSTATUS fin_st = 0xdeadbeef;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == FALSE); /* partial progress, keeps waiting */
        assert(g_env.has_queued_async && g_env.live_allocs == 1 && g_env.wire_len == 4096);
        assert(mock_deliver_apc(STATUS_IO_TIMEOUT, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 4096);
        assert(fin_st == STATUS_SUCCESS && fin_info == 4096);
        assert(io.Status == STATUS_SUCCESS && io.Information == 4096);
        assert(g_env.clear_write_calls == 1 && g_env.afd_poll_write == 0);
        assert(g_env.wire_len == 4096 && memcmp(g_env.wire, payload, 4096) == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 1d. Initial zero-byte EAGAIN -> queued STATUS_PENDING -> STATUS_ALERTED partial write -> deferred ECONNRESET */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_err(STATUS_DEVICE_NOT_READY);
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        push_try_write(4096);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING && g_env.has_queued_async);
        NTSTATUS fin_st = 0xdeadbeef;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == FALSE);
        assert(mock_deliver_apc(STATUS_CONNECTION_RESET, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 4096);
        assert(fin_st == STATUS_SUCCESS && fin_info == 4096);
        assert(io.Status == STATUS_SUCCESS && io.Information == 4096);
        assert(g_env.clear_write_calls == 1 && g_env.afd_poll_write == 0);
        assert(g_env.wire_len == 4096 && memcmp(g_env.wire, payload, 4096) == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 1e. Initial zero-byte EAGAIN -> queued STATUS_PENDING -> STATUS_ALERTED partial write -> next STATUS_ALERTED try_send() ECONNRESET */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_err(STATUS_DEVICE_NOT_READY);
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        push_try_write(3072);
        push_try_err(STATUS_CONNECTION_RESET);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING && g_env.has_queued_async);
        NTSTATUS fin_st = 0xdeadbeef;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == FALSE);
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 3072);
        assert(fin_st == STATUS_SUCCESS && fin_info == 3072);
        assert(io.Status == STATUS_SUCCESS && io.Information == 3072);
        assert(g_env.clear_write_calls == 1 && g_env.afd_poll_write == 0);
        assert(g_env.wire_len == 3072 && memcmp(g_env.wire, payload, 3072) == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 1f. Initial zero-byte EAGAIN -> non-overlapped sync socket (sb==0) -> STATUS_ALERTED partial write -> deferred ECONNRESET */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, FILE_SYNCHRONOUS_IO_NONALERT, FALSE, FALSE);
        push_try_err(STATUS_DEVICE_NOT_READY);
        push_srv(STATUS_PENDING, 0x555, FILE_SYNCHRONOUS_IO_NONALERT, FALSE, TRUE);
        push_try_write(5120);
        g_env.wait_apc_seq[0] = STATUS_ALERTED;
        g_env.wait_apc_seq[1] = STATUS_CONNECTION_RESET;
        g_env.wait_apc_seq_cnt = 2;
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        ULONG sent = 0;
        assert(st == STATUS_SUCCESS && ws2_eval(st, &io, &sent) == 0 && sent == 5120);
        assert(io.Status == STATUS_SUCCESS && io.Information == 5120);
        assert(g_env.clear_write_calls == 1 && g_env.afd_poll_write == 0);
        assert(g_env.wire_len == 5120 && memcmp(g_env.wire, payload, 5120) == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 1g. Initial zero-byte EAGAIN -> retry STATUS_ALERTED partial write -> STATUS_PENDING -> deferred SO_SNDTIMEO */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_err(STATUS_DEVICE_NOT_READY);
        push_srv(STATUS_ALERTED, 0x666, 0, FALSE, TRUE);
        push_try_write(2048);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING && g_env.has_queued_async && g_env.direct_result_calls == 1);
        assert(g_env.direct_result_status == STATUS_PENDING && g_env.direct_result_info == 2048);
        NTSTATUS fin_st = 0xdeadbeef;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_IO_TIMEOUT, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 2048);
        assert(fin_st == STATUS_SUCCESS && fin_info == 2048);
        assert(io.Status == STATUS_SUCCESS && io.Information == 2048);
        assert(g_env.clear_write_calls == 1 && g_env.afd_poll_write == 0);
        assert(g_env.wire_len == 2048 && memcmp(g_env.wire, payload, 2048) == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 2a. Short write + deferred hard error (ECONNRESET) directly from wineserver */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING);
        NTSTATUS fin_st = 0;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_CONNECTION_RESET, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 4096);
        assert(fin_st == STATUS_SUCCESS && io.Status == STATUS_SUCCESS && io.Information == 4096);
        assert(g_env.clear_write_calls == 1 && g_env.afd_poll_write == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 2b. Short write + deferred ECONNRESET on non-overlapped sync socket (server/async.c sb==0) */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, FILE_SYNCHRONOUS_IO_NONALERT, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_PENDING, 0x555, FILE_SYNCHRONOUS_IO_NONALERT, FALSE, TRUE);
        g_env.run_apc_in_wait = TRUE;
        g_env.wait_apc_status = STATUS_CONNECTION_RESET;
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        ULONG sent = 0;
        assert(st == STATUS_SUCCESS && ws2_eval(st, &io, &sent) == 0 && sent == 4096);
        assert(io.Status == STATUS_SUCCESS && io.Information == 4096);
        assert(g_env.clear_write_calls == 1 && g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 2c. Short write + deferred STATUS_ALERTED followed by try_send() hard ECONNRESET */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        push_try_err(STATUS_CONNECTION_RESET);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING);
        NTSTATUS fin_st = 0;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 4096);
        assert(fin_st == STATUS_SUCCESS && io.Status == STATUS_SUCCESS && io.Information == 4096);
        assert(g_env.clear_write_calls == 1 && g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 2d. Short write + deferred STATUS_ALERTED with server_get_unix_fd() failure (no leak) */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        g_env.get_unix_fd_status = STATUS_INVALID_HANDLE;
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING);
        NTSTATUS fin_st = 0;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 4096);
        assert(fin_st == STATUS_SUCCESS && io.Status == STATUS_SUCCESS && io.Information == 4096);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 3a. Short write + immediate FIONBIO transition (non-empty write_q -> STATUS_DEVICE_NOT_READY) */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_DEVICE_NOT_READY, 0, 0, TRUE, FALSE);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        ULONG sent = 0;
        assert(st == STATUS_SUCCESS && ws2_eval(st, &io, &sent) == 0 && sent == 16384);
        assert(g_env.has_rem_async && g_env.rem_data_len == 12288);
        assert(memcmp(g_env.wire, payload, 4096) == 0);
        assert(memcmp(g_env.rem_data, payload + 4096, 12288) == 0);
        cleanup_rem_async();
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 3b. Short write + immediate FIONBIO transition (empty write_q -> STATUS_ALERTED nonblocking) */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_ALERTED, 0x777, 0, TRUE, FALSE);
        push_try_write(1024);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        ULONG sent = 0;
        assert(st == STATUS_SUCCESS && ws2_eval(st, &io, &sent) == 0 && sent == 16384);
        assert(g_env.has_rem_async && g_env.rem_data_len == 11264);
        assert(g_env.wire_len == 5120 && memcmp(g_env.wire, payload, 5120) == 0);
        assert(memcmp(g_env.rem_data, payload + 5120, 11264) == 0);
        cleanup_rem_async();
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 4a. Short write + tail allocation failure (non-blocking fast-path) */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, TRUE, FALSE);
        push_try_write(4096);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        g_env.fail_alloc_on = g_env.alloc_count + 1; /* fail rem_async allocation */
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        ULONG sent = 0;
        assert(st == STATUS_SUCCESS && ws2_eval(st, &io, &sent) == 0 && sent == 4096);
        assert(!g_env.has_rem_async && g_env.clear_write_calls == 1 && g_env.afd_poll_write == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 4b. Short write + immediate FIONBIO + tail allocation failure */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_DEVICE_NOT_READY, 0, 0, TRUE, FALSE);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        g_env.fail_alloc_on = g_env.alloc_count + 1;
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        ULONG sent = 0;
        assert(st == STATUS_SUCCESS && ws2_eval(st, &io, &sent) == 0 && sent == 4096);
        assert(!g_env.has_rem_async && g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 4c. Short write + STATUS_ALERTED FIONBIO + tail allocation failure */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_ALERTED, 0x888, 0, TRUE, FALSE);
        push_try_write(1024);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        g_env.fail_alloc_on = g_env.alloc_count + 1;
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        ULONG sent = 0;
        assert(st == STATUS_SUCCESS && ws2_eval(st, &io, &sent) == 0 && sent == 5120);
        assert(!g_env.has_rem_async && g_env.clear_write_calls == 1);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 5a. Control: stock overlapped send (FORCE_ASYNC) MUST preserve deferred SO_SNDTIMEO / ECONNRESET */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        push_try_write(4096);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, SERVER_SOCKET_IO_FORCE_ASYNC);
        assert(st == STATUS_PENDING);
        NTSTATUS fin_st = 0;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == FALSE);
        assert(mock_deliver_apc(STATUS_IO_TIMEOUT, &fin_st, &fin_info) == TRUE);
        assert(fin_st == STATUS_IO_TIMEOUT && io.Status == STATUS_IO_TIMEOUT && io.Information == 4096);
        assert(g_env.clear_write_calls == 0 && g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 5b. Control: blocking fast-path pure EAGAIN (sent_len == 0) MUST preserve deferred SO_SNDTIMEO */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_err(STATUS_DEVICE_NOT_READY);
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING);
        NTSTATUS fin_st = 0;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_IO_TIMEOUT, &fin_st, &fin_info) == TRUE);
        assert(fin_st == STATUS_IO_TIMEOUT && io.Status == STATUS_IO_TIMEOUT && io.Information == 0);
        assert(g_env.clear_write_calls == 0 && g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 5c. Control: blocking fast-path short write + deferred STATUS_ALERTED full completion */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, 0, FALSE, FALSE);
        push_try_write(4096);
        push_srv(STATUS_PENDING, 0, 0, FALSE, TRUE);
        push_try_write(12288);
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_PENDING);
        NTSTATUS fin_st = 0;
        ULONG_PTR fin_info = 0;
        assert(mock_deliver_apc(STATUS_ALERTED, &fin_st, &fin_info) == TRUE);
        ULONG sent = 0;
        assert(ws2_eval(st, &io, &sent) == 0 && sent == 16384);
        assert(fin_st == STATUS_SUCCESS && io.Status == STATUS_SUCCESS && io.Information == 16384);
        assert(g_env.clear_write_calls == 0);
        assert(g_env.wire_len == 16384 && memcmp(g_env.wire, payload, 16384) == 0);
        assert(g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    /* 5d. Control: blocking fast-path pure EAGAIN (sent_len == 0) on non-overlapped sync socket MUST preserve deferred SO_SNDTIMEO without touching IOSB */
    {{
        env_reset();
        IO_STATUS_BLOCK io = {{ .Status = STATUS_PENDING, .Information = 0 }};
        push_srv(STATUS_ALERTED, 0, FILE_SYNCHRONOUS_IO_NONALERT, FALSE, FALSE);
        push_try_err(STATUS_DEVICE_NOT_READY);
        push_srv(STATUS_PENDING, 0x555, FILE_SYNCHRONOUS_IO_NONALERT, FALSE, TRUE);
        g_env.run_apc_in_wait = TRUE;
        g_env.wait_apc_status = STATUS_IO_TIMEOUT;
        struct async_send_ioctl *a = make_send(sock_h, payload, sizeof(payload));
        NTSTATUS st = sock_send(sock_h, ev_h, NULL, NULL, &io, 7, a, 0);
        assert(st == STATUS_IO_TIMEOUT);
        assert(io.Status == STATUS_PENDING && io.Information == 0);
        assert(g_env.clear_write_calls == 0 && g_env.live_allocs == 0 && g_env.live_fds == 0);
        passed++;
    }}

    assert(passed == 20);
    printf("PASS  H1 socket sync-send fault-injection unit tests (%d scenarios)\\n", passed);
    return 0;
}}
"""
out_c.write_text(harness, encoding="utf-8")
PY
/usr/bin/clang -O2 -Wall -Werror -o "$scratch/h1-fault-test" "$scratch/h1-fault-test.c"
"$scratch/h1-fault-test"
# - All raw Mach-O binaries inside overlay must have minos <= 15.0
for macho in "$scratch/overlay/bin/wineserver" "$scratch/overlay/$unix/"*.so; do
  minos=$(/usr/bin/otool -arch all -l "$macho" | awk '/minos /{print $2; exit}')
  awk -v m="$minos" 'BEGIN { exit !(m + 0 <= 15.0) }' || {
    echo "Mach-O minos > 15.0 on $macho ($minos)" >&2
    exit 1
  }
done
# - Zero $HOME/ build path leaks inside unpacked overlay
home_slug=$(printf '%s' "$HOME" | tr / -)-
if grep -rlaF -e "$HOME/" -e "$home_slug" "$scratch/overlay" >/dev/null 2>&1; then
  echo "Build path leak detected in $overlay" >&2
  exit 1
fi
# - Wave A3 direct binary markers (CrossArch protect-lock, GCMouse queue+coalesce, orderout/1x, msync dedup, MW19 ntoskrnl.exe)
grep -aFq 'libcrossarchitecture.dll' "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll"
grep -aFq 'NotifyMemoryProtect' "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll"
grep -aFq 'setHandlerQueue:' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'org.winehq.winemac.gcmouse' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'SIL_GCMOUSE_QUEUE' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'SIL_GCMOUSE_COALESCE' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'clearBackingForDirectDisplay' "$scratch/overlay/$unix/winemac.so"
grep -aFq 'node memory pool exhausted' "$scratch/overlay/bin/wineserver"
[ "$(/usr/bin/shasum -a 256 "$scratch/overlay/lib/wine/aarch64-windows/ntoskrnl.exe" | awk '{print $1}')" = \
  "e591d3f18699e1bb2b5bc0e8d810eac4d3c3eade6f34fa1f238195c8a7bc49f4" ]

# Permanent ABI allowlist guard: every *-crossarch-abi.sh script MUST accept the actual
# aarch64-windows/ntdll.dll shipped inside crossarch-overlay.tar.xz (while rejecting unknown hashes).
(
  ov_ntdll_sha=$(/usr/bin/shasum -a 256 "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll" | awk '{print $1}')
  abi_eng="$scratch/abi-eng"
  mkdir -p "$abi_eng/lib/wine/aarch64-windows" "$abi_eng/lib/wine/aarch64-unix" \
           "$abi_eng/lib/external/CrossArchitecture.framework"
  cp "$scratch/overlay/lib/wine/aarch64-windows/ntdll.dll" "$abi_eng/lib/wine/aarch64-windows/ntdll.dll"
  : > "$abi_eng/lib/wine/aarch64-windows/libcrossarchitecture.dll"
  : > "$abi_eng/lib/wine/aarch64-unix/libcrossarchitecture.so"
  : > "$abi_eng/lib/external/CrossArchitecture.framework/CrossArchitecture"
  : > "$scratch/abi-mw167"
  . "$kit/tools/coldwar-crossarch-abi.sh"
  . "$kit/tools/bo6-crossarch-abi.sh"
  . "$kit/tools/iw8-crossarch-abi.sh"
  sil_digest_file() {
    case "${1##*/}" in
      ntdll.dll) /usr/bin/shasum -a 256 < "$1" | awk '{print $1}' ;;
      libcrossarchitecture.dll) echo ac9f3084ebac6506b8712608d78b3bb4afe198edd393106d74df9a09ba3d8144 ;;
      libcrossarchitecture.so)  echo 66bbc0c74a120be7dd4b15f42e73508127dfedfd0dd72deb0d104e817f9d1a33 ;;
      CrossArchitecture)        echo 124d02333d0f2dc4c282f6791e7dd0561fd3bd3101ebbdd2863866ba86efe0c9 ;;
      abi-mw167)                echo f2db05ac8b69e6a4042c896a8cabe03b3074e2df72cf610de606b76f6bdd192a ;;
    esac
  }
  [ "$(sil_coldwar_crossarch_abi "$abi_eng")" = "gptk4b4" ] || {
    echo "FAIL: coldwar-crossarch-abi.sh rejected overlay ntdll.dll ($ov_ntdll_sha)" >&2; exit 1
  }
  [ "$(sil_bo6_crossarch_abi "$abi_eng")" = "gptk4b4" ] || {
    echo "FAIL: bo6-crossarch-abi.sh rejected overlay ntdll.dll ($ov_ntdll_sha)" >&2; exit 1
  }
  [ "$(sil_iw8_crossarch_abi mw167 "$scratch/abi-mw167" "$abi_eng")" = "mw167" ] || {
    echo "FAIL: iw8-crossarch-abi.sh rejected overlay ntdll.dll ($ov_ntdll_sha)" >&2; exit 1
  }
  printf 'tampered' > "$abi_eng/lib/wine/aarch64-windows/ntdll.dll"
  [ -z "$(sil_coldwar_crossarch_abi "$abi_eng")" ] || { echo "FAIL: coldwar-crossarch-abi.sh accepted unknown ntdll.dll" >&2; exit 1; }
  [ -z "$(sil_bo6_crossarch_abi "$abi_eng")" ]     || { echo "FAIL: bo6-crossarch-abi.sh accepted unknown ntdll.dll" >&2; exit 1; }
  [ -z "$(sil_iw8_crossarch_abi mw167 "$scratch/abi-mw167" "$abi_eng")" ] || { echo "FAIL: iw8-crossarch-abi.sh accepted unknown ntdll.dll" >&2; exit 1; }
)

sha=8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9
for script in bo7-kronos mw4 mw19 tools/iw8mod; do
  source="$kit/$script.sh"
  grep -Fq "_ca_wine_sha256=\"$sha\"" "$source"
  grep -Fq -- '-crossarch-engine.tmp.XXXXXX' "$source"
  grep -Fq '/bin/bash "$kit/tools/crossarch-overlay.sh"' "$source"
done
grep -Fq "SIL_CA_WINE_SHA256=\"$sha\"" "$kit/tools/crossarch-engine.sh"
grep -Fq "$sha" "$kit/tools/bo6-crossarch.sh"
echo "PASS  Wine delta payload (v3), invariants, and launcher references"
[ "$#" -gt 0 ] || exit 0

[ "$(/usr/bin/shasum -a 256 < "$1" | awk '{print $1}')" = "$sha" ]
mkdir "$scratch/base"
/usr/bin/tar -xJf "$1" -C "$scratch/base"
stock=$(find "$scratch/base" -mindepth 1 -maxdepth 1 -type d)
for game in bo7 mw4 mw19 iw8; do
  stage=$(mktemp -d "$scratch/$game-crossarch-engine.tmp.XXXXXX")
  top="$stage/${stock##*/}"
  mkdir -p "$top/bin" "$top/$unix" "$top/lib/wine/"{aarch64,i386}-windows
  cp "$stock/$unix/"*.so "$top/$unix/"
  cp "$top/$unix/winebus.so" "$top/$unix/winebus.so.stock"
  if [ "$game" = bo7 ]; then
    printf '\n' >> "$top/$unix/ntdll.so"
    if /bin/bash "$helper" "$overlay" "$top" >"$scratch/error" 2>&1; then
      echo "Unexpected success on modified input" >&2
      exit 1
    fi
    grep -Fq 'SHA-256 mismatch in base' "$scratch/error"
    [ ! -e "$top/bin/wineserver" ]
    cp "$stock/$unix/ntdll.so" "$top/$unix/ntdll.so"
  fi
  /bin/bash "$helper" "$overlay" "$top"
  (cd "$top" && /usr/bin/shasum -a 256 --quiet --strict -c "$patches/output.sha256")
  cmp "$stock/$unix/winebus.so" "$top/$unix/winebus.so.stock"
  [ -x "$top/bin/wineserver" ] && [ -x "$top/$unix/ntdll.so" ] || exit 1
  if [ "$game" = bo7 ]; then
    # Wave A3 patched Unix .so verification (SDL2 retained per Inv #14, minos <= 15.0, feature markers)
    grep -aFq 'SDL_Init' "$top/$unix/winebus.so"
    grep -aFq 'libSDL2-2.0.0.dylib' "$top/$unix/winebus.so"
    grep -aFq 'SIL_SDL_REPORT_MS' "$top/$unix/winebus.so"
    /usr/bin/otool -l "$top/$unix/winebus.so" | grep -Fq '@loader_path/../../'
    grep -aFq 'SIL_SOCK_SYNC_SEND' "$top/$unix/ntdll.so"
    grep -aFq 'SIL_COREAUDIO_DEV_PERIOD' "$top/$unix/winecoreaudio.so"
    # Strict Apple codesign verification on all reconstructed Unix modules
    /usr/bin/codesign --verify --strict "$top/$unix/"*.so
    # Verify H1/M8/M9 fixes and runtime shim hooks in reconstructed Unix modules
    /usr/bin/python3 -I - "$top/$unix" <<'PY'
from pathlib import Path
import struct, subprocess, sys

unix = Path(sys.argv[1])

def disasm_fn(path, sym):
    nm = subprocess.check_output(["/usr/bin/nm", "-n", str(path)], text=True).splitlines()
    syms = []
    for line in nm:
        p = line.split()
        if len(p) == 3 and p[1] in ("t", "T"):
            syms.append((int(p[0], 16), p[2]))
    for i, (addr, name) in enumerate(syms):
        if name == sym:
            end = syms[i + 1][0] if i + 1 < len(syms) else addr + 0x800
            return subprocess.check_output(
                ["/usr/bin/objdump", "-d", f"--start-address={hex(addr)}", f"--stop-address={hex(end)}", str(path)],
                text=True,
            )
    raise AssertionError(f"{sym} not found in {path}")

def load_va_map(path):
    data = path.read_bytes()
    _, _, _, _, ncmds, _, _, _ = struct.unpack("<IIIIIIII", data[:32])
    pos, segs = 32, []
    for _ in range(ncmds):
        cmd, csz = struct.unpack("<II", data[pos:pos + 8])
        if cmd == 0x19:
            vm, vs, fo, fs = struct.unpack("<QQQQ", data[pos + 24:pos + 56])
            segs.append((vm, vs, fo, fs))
        pos += csz
    def va_to_foff(va):
        for vm, vs, fo, fs in segs:
            if vm <= va < vm + fs:
                return fo + (va - vm)
        raise AssertionError(f"VA {va:#x} unmapped in {path}")
    nm = {}
    for line in subprocess.check_output(["/usr/bin/nm", "-n", str(path)], text=True).splitlines():
        p = line.split()
        if len(p) == 3:
            nm[p[2]] = int(p[0], 16)
    return data, va_to_foff, nm

# H1: _sock_send has reachable partial-progress recovery, arms sync_fast_partial unconditionally
# on blocking retry (not gated by initial sent_len), and _async_send_proc preserves sync_fast_partial on deferred errors/timeouts
ss = disasm_fn(unix / "ntdll.so", "_sock_send")
assert ss.count("<_sock_send_queue_remaining>") >= 3, "H1: missing reachable _sock_send_queue_remaining recovery call"
assert ss.count("<_file_complete_async>") >= 2, "H1: missing _file_complete_async on partial-progress recovery"
ss_lines = ss.splitlines()
idx_sfp = next((i for i, l in enumerate(ss_lines) if ", #0x240]" in l and "\tstr\t" in l), None)
assert idx_sfp is not None and idx_sfp >= 2, "H1: missing sync_fast_partial store in _sock_send"
prev_win = "\n".join(ss_lines[max(0, idx_sfp - 3):idx_sfp])
assert "#0x230]" not in prev_win and "\tcbz\t" not in prev_win, f"H1: sync_fast_partial store still gated by sent_len:\n{prev_win}"
asp = disasm_fn(unix / "ntdll.so", "_async_send_proc")
assert "<_try_send>" in asp, "H1: missing _try_send in _async_send_proc"
assert "<_wine_server_call>" in asp, "H1: missing SERVER_SOCKET_IO_CLEAR_WRITE server call in _async_send_proc"
assert "str\twzr," in asp, "H1: missing *status = STATUS_SUCCESS store in _async_send_proc"
assert "stlr\twzr," in asp, "H1: missing sync_fast_iosb release store in _async_send_proc"

# M8: _set_report_from_joystick_event flushes ball immediately and clears rel axes (4 calls to _hid_device_set_rel_axis)
je = disasm_fn(unix / "winebus.so", "_set_report_from_joystick_event")
assert je.count("<_hid_device_set_rel_axis>") >= 4, "M8: expected set+clear _hid_device_set_rel_axis calls"

# M9: _unix_start checks _create_unix_thread status and rolls back playing with stlr wzr
us = disasm_fn(unix / "winecoreaudio.so", "_unix_start")
assert "<_create_unix_thread>" in us, "M9: missing _create_unix_thread call in _unix_start"
assert "stlr\twzr," in us, "M9: missing atomic rollback of playing in _unix_start"

# Runtime shim opcodes: ntdll.so (_usr1_handler + _restore_context+0x1c) and winecoreaudio.so (_unix_get_endpoint_ids+0x3c)
data, v2f, nm = load_va_map(unix / "ntdll.so")
u_pro = struct.unpack("<7I", data[v2f(nm["_usr1_handler"]):v2f(nm["_usr1_handler"]) + 28])
assert u_pro[4] == 0xa9044ff4 and u_pro[5] == 0xa9057bfd and u_pro[6] == 0x910143fd
rc = struct.unpack("<4I", data[v2f(nm["_restore_context"] + 0x1c):v2f(nm["_restore_context"] + 0x1c) + 16])
assert rc[0] == 0xf9408420 and (rc[1] & 0xFC000000) == 0x94000000 and rc[2] == 0xf94082a8 and (rc[3] & 0xFF00001F) == 0x34000000

data, v2f, nm = load_va_map(unix / "winecoreaudio.so")
ep = struct.unpack("<3I", data[v2f(nm["_unix_get_endpoint_ids"] + 0x3c):v2f(nm["_unix_get_endpoint_ids"] + 0x3c) + 12])
assert ep[0] == 0xb9400008 and (ep[1] & 0xFF00001F) == 0x34000008 and ep[2] == 0x7100051f
PY
    for mod in ntdll winebus winecoreaudio; do
      minos=$(/usr/bin/otool -arch all -l "$top/$unix/$mod.so" | awk '/minos /{print $2; exit}')
      awk -v m="$minos" 'BEGIN { exit !(m + 0 <= 15.0) }' || {
        echo "Patched $mod.so minos > 15.0 ($minos)" >&2
        exit 1
      }
    done
    (
      . "$kit/tools/crossarch-engine.sh"
      sil_ca_verify_winebus_sdl "$top"
      cp "$top/$unix/winebus.so.stock" "$scratch/winebus.so.stock.copy"
      sil_ca_restore_sdl_winebus "$top" "$scratch/winebus.so.stock.copy"
      [ ! -e "$scratch/winebus.so.stock.copy" ]
      grep -aFq 'SIL_SDL_REPORT_MS' "$top/$unix/winebus.so"
      grep -aFq 'SDL_Init' "$top/$unix/winebus.so"
    )
  fi
  echo "PASS  $game Wine stage"
done
