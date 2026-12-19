from pathlib import Path

def edit(filename, before, after):
    path = Path(filename)
    text = path.read_text()
    if before not in text:
        raise ValueError(filename + ' ' + before)
    path.write_text(text.replace(before, after, 1))

account_lookup = r'''
static struct passwd *smbserver_account(TALLOC_CTX *ctx, const char *name, uid_t id)
{
    const char *accounts = getenv("SMBSERVER_ACCOUNTS");
    uid_t uid = 100000;
    if (accounts == NULL || geteuid() == 0) return NULL;
    while (*accounts) {
        size_t length = strcspn(accounts, ",");
        if ((name == NULL && id == uid) ||
            (name != NULL && strlen(name) == length && strncasecmp(accounts, name, length) == 0)) {
            char username[32];
            struct passwd account = {0};
            if (length == 0 || length >= sizeof(username)) return NULL;
            memcpy(username, accounts, length);
            username[length] = 0;
            account.pw_name = username;
            account.pw_passwd = "*";
            account.pw_gecos = username;
            account.pw_dir = "/var/empty";
            account.pw_shell = "/usr/bin/false";
            account.pw_uid = uid;
            account.pw_gid = getgid();
            return tcopy_passwd(ctx, &account);
        }
        accounts += length;
        if (*accounts == ',') accounts++;
        uid++;
    }
    return NULL;
}

'''
pw = 'lib/util/util_pw.c'
edit(pw, 'struct passwd *getpwnam_alloc(', account_lookup + 'struct passwd *getpwnam_alloc(')
edit(pw, 'temp = getpwnam(name);', '''temp = smbserver_account(mem_ctx, name, 0);
    if (temp != NULL) return temp;
    temp = getpwnam(name);''')
edit(pw, 'temp = getpwuid(uid);', '''temp = smbserver_account(mem_ctx, NULL, uid);
    if (temp != NULL) return temp;
    temp = getpwuid(uid);''')
edit('source3/lib/username.c', 'pw = getpwnam(name);', 'pw = getpwnam_alloc(talloc_tos(), name);')
edit('lib/util/util_paths.c', 'return talloc_asprintf(mem_ctx, "%s/%s", get_dyn_MODULESDIR(), name);', '''const char *directory = getenv("SMBSERVER_MODULES");
    return talloc_asprintf(mem_ctx, "%s/%s", directory ? directory : get_dyn_MODULESDIR(), name);''')
server = 'source3/smbd/server.c'
edit(server, 's->fd = open_socket_in_protocol(SOCK_STREAM, protocol, ifss, port, rebind);', '''if (getenv("SMBSERVER_LISTENERS") != NULL) {
        int count = atoi(getenv("SMBSERVER_LISTENERS"));
        s->fd = -EADDRNOTAVAIL;
        for (int i = 0; i < count; i++) {
            struct sockaddr_in bound = {0};
            socklen_t len = sizeof(bound);
            if (getsockname(3 + i, (struct sockaddr *)&bound, &len) == 0 &&
                bound.sin_family == AF_INET && ifss->ss_family == AF_INET &&
                bound.sin_port == htons(port) &&
                bound.sin_addr.s_addr == ((const struct sockaddr_in *)ifss)->sin_addr.s_addr) {
                s->fd = 3 + i;
                smb_set_close_on_exec(s->fd);
                break;
            }
        }
    } else {
        s->fd = open_socket_in_protocol(SOCK_STREAM, protocol, ifss, port, rebind);
    }''')
edit(server, 'if (lp_interfaces() && lp_bind_interfaces_only()) {', '''if (getenv("SMBSERVER_LISTENERS") != NULL) {
        int count = atoi(getenv("SMBSERVER_LISTENERS"));
        for (int i = 0; i < count; i++) {
            struct sockaddr_storage bound = {0};
            socklen_t len = sizeof(bound);
            if (getsockname(3 + i, (struct sockaddr *)&bound, &len) != 0 ||
                smbd_open_socket_for_ip(parent, ev_ctx, &bound, false) != 1) return false;
        }
    } else if (lp_interfaces() && lp_bind_interfaces_only()) {''')
edit('source3/utils/smbpasswd.c', 'int main(int argc, char **argv)', '''extern bool E_md4hash(const char *, uint8_t[16]);

static int smbserver_password(void)
{
    char password[257];
    uint8_t digest[16];
    if (fgets(password, sizeof(password), stdin) == NULL) return 1;
    password[strcspn(password, "\\n")] = 0;
    if (!E_md4hash(password, digest)) return 1;
    memset_s(password, sizeof(password), 0, sizeof(password));
    return fwrite(digest, 1, sizeof(digest), stdout) == sizeof(digest) ? 0 : 1;
}

int main(int argc, char **argv)''')
edit('source3/utils/smbpasswd.c', 'local_flags = process_options(argc, argv, local_flags, lp_ctx);', '''if (argc == 2 && strcmp(argv[1], "--smbserver-password") == 0) {
        return smbserver_password();
    }
    local_flags = process_options(argc, argv, local_flags, lp_ctx);''')
edit('dynconfig/dynconfig.c', 'return dyn_##name;', '''const char *runtime = getenv("SMBSERVER_" #name); \\
    return runtime != NULL ? runtime : dyn_##name;''')
edit('source3/utils/wscript_build', '                 PASSWD_UTIL\n                 PASSCHANGE', '                 PASSWD_UTIL\n                 LIBCLI_AUTH\n                 PASSCHANGE')
edit('source3/rpc_server/rpc_host.c', 'dyn_SAMBA_LIBEXECDIR, frame', 'get_dyn_SAMBA_LIBEXECDIR(), frame')
telemetry = r'''
#include <netinet/tcp.h>

static void smbserver_sample(struct tevent_context *ev,
                             struct tevent_timer *timer,
                             struct timeval now, void *private_data)
{
    struct smbXsrv_connection *connection = private_data;
    struct tcp_connection_info counters = {0};
    struct sockaddr_in peer = {0};
    socklen_t size = sizeof(counters);
    int socket_fd = connection->transport.sock;
    const char *channel = getenv("SMBSERVER_STATS");
    char message[128];
    char ip[INET_ADDRSTRLEN];
    int length;
    if (channel == NULL || socket_fd < 0) return;
    if (getsockopt(socket_fd, IPPROTO_TCP, TCP_CONNECTION_INFO, &counters, &size) != 0) return;
    size = sizeof(peer);
    if (getpeername(socket_fd, (struct sockaddr *)&peer, &size) != 0 ||
        peer.sin_family != AF_INET ||
        inet_ntop(AF_INET, &peer.sin_addr, ip, sizeof(ip)) == NULL) return;
    length = snprintf(message, sizeof(message), "%s %u %llu %llu",
                      ip, (unsigned)ntohs(peer.sin_port),
                      (unsigned long long)counters.tcpi_rxbytes,
                      (unsigned long long)counters.tcpi_txbytes);
    if (length > 0 && length < sizeof(message)) {
        send(atoi(channel), message, length, MSG_DONTWAIT);
    }
    tevent_add_timer(ev, connection, tevent_timeval_current_ofs(0, 500000),
                     smbserver_sample, connection);
}

'''
process = 'source3/smbd/smb2_process.c'
edit(process, 'NTSTATUS smbd_add_connection(', telemetry + 'NTSTATUS smbd_add_connection(')
edit(process, '*_xconn = xconn;\n\tTALLOC_FREE(frame);\n\treturn NT_STATUS_OK;\n}\n\nstatic bool uid_in_use', '''*_xconn = xconn;
    smbserver_sample(client->raw_ev_ctx, NULL, tevent_timeval_current(), xconn);
    TALLOC_FREE(frame);
    return NT_STATUS_OK;
}

static bool uid_in_use''')
edit(server, 'exit_server("Could not bind to any sockets\\n");\n\t}', '''exit_server("Could not bind to any sockets\\n");
    }
    if (getenv("SMBSERVER_STATS") != NULL) {
        int channel = atoi(getenv("SMBSERVER_STATS"));
        smb_set_close_on_exec(channel);
        send(channel, "ready", 5, MSG_DONTWAIT);
    }''')

vfs = 'source3/modules/vfs_default.c'
edit(vfs, 'flags |= RENAME_NOREPLACE;', 'flags |= RENAME_EXCL;')
edit(vfs, 'result = renameat2(', 'result = renameatx_np(')
