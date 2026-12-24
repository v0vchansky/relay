// One session only. No access to the subscription, Xray executable or user config.
// All network settings below belong to an ephemeral utun or Dynamic Store session.
#import <Foundation/Foundation.h>
#import <SystemConfiguration/SystemConfiguration.h>
#include <sys/socket.h>
#include <sys/kern_control.h>
#include <sys/sys_domain.h>
#include <sys/ioctl.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <net/if.h>
#include <net/if_utun.h>
#include <spawn.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <errno.h>

static bool run(char *const args[]) {
    pid_t pid;
    char *env[] = {"PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=C", NULL};
    if (posix_spawn(&pid, args[0], NULL, NULL, args, env)) return false;
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) if (errno != EINTR) return false;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static int createTunnel(char name[IFNAMSIZ]) {
    int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
    if (fd < 0 || fcntl(fd, F_SETFD, FD_CLOEXEC) < 0) return -1;
    struct ctl_info info = {0};
    strlcpy(info.ctl_name, UTUN_CONTROL_NAME, sizeof(info.ctl_name));
    if (ioctl(fd, CTLIOCGINFO, &info) < 0) return -1;
    struct sockaddr_ctl addr = {
        .sc_len = sizeof(addr), .sc_family = AF_SYSTEM, .ss_sysaddr = AF_SYS_CONTROL,
        .sc_id = info.ctl_id, .sc_unit = 0
    };
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0) return -1;
    socklen_t n = IFNAMSIZ;
    if (getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &n) < 0) return -1;
    if (strncmp(name, "utun", 4) != 0) return -1;
    return fd;
}

static bool sendTunnel(int control, int fd) {
    char byte = 'T';
    struct iovec vec = {&byte, 1};
    union {struct cmsghdr align; char buf[CMSG_SPACE(sizeof(int))];} data = {0};
    struct msghdr msg = {.msg_iov=&vec, .msg_iovlen=1, .msg_control=data.buf,
                          .msg_controllen=sizeof(data.buf)};
    struct cmsghdr *header = CMSG_FIRSTHDR(&msg);
    header->cmsg_level = SOL_SOCKET;
    header->cmsg_type = SCM_RIGHTS;
    header->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(header), &fd, sizeof(fd));
    return sendmsg(control, &msg, 0) == 1;
}

static bool configureRoutes(char *name) {
    // Leave the default route in place for sockets bound to the physical link.
    // Do not replace routes owned by another VPN. An error tears down this utun.
    if (!run((char *[]){"/sbin/ifconfig",name,"inet","198.18.0.1","198.18.0.2",
                        "netmask","255.255.255.252","mtu","1400","up",NULL})) return false;
    if (!run((char *[]){"/sbin/ifconfig",name,"inet6","fd76:7265:6c61:7900::1",
                        "prefixlen","64","alias",NULL})) return false;
    char *prefixes[] = {"0.0.0.0/1","128.0.0.0/1","::/1","8000::/1"};
    for (int i=0; i<4; i++) {
        if (!run((char *[]){"/sbin/route","-n","add",i<2 ? "-inet" : "-inet6",
                            "-net",prefixes[i],"-interface",name,NULL})) return false;
    }
    return true;
}

static SCDynamicStoreRef temporaryDNS(char *name) {
    SCDynamicStoreRef store = SCDynamicStoreCreate(NULL, CFSTR("Relay VPN"), NULL, NULL);
    if (!store) return NULL;
    NSString *key = [NSString stringWithFormat:@"State:/Network/Service/Relay-%s/DNS", name];
    NSDictionary *settings = @{@"ServerAddresses": @[@"1.1.1.1", @"1.0.0.1"],
                               @"SupplementalMatchDomains": @[@""],
                               @"SupplementalMatchOrders": @[@1], @"SearchOrder": @1};
    if (!SCDynamicStoreAddTemporaryValue(store, (__bridge CFStringRef)key, (__bridge CFDictionaryRef)settings)) {
        CFRelease(store);
        return NULL;
    }
    return store;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (geteuid() != 0 || argc != 2) return 1;
        signal(SIGPIPE, SIG_IGN);
        alarm(25);
        struct sockaddr_un address = {.sun_family=AF_UNIX};
        if (strlcpy(address.sun_path, argv[1], sizeof(address.sun_path)) >= sizeof(address.sun_path)) return 2;
        address.sun_len = SUN_LEN(&address);
        int control = socket(AF_UNIX, SOCK_STREAM, 0);
        if (control < 0 || fcntl(control, F_SETFD, FD_CLOEXEC) < 0 ||
            connect(control, (struct sockaddr *)&address, address.sun_len) < 0) return 3;
        uid_t uid; gid_t gid;
        if (getpeereid(control, &uid, &gid) != 0 || uid == 0) return 4;
        char name[IFNAMSIZ] = {0};
        int fd = createTunnel(name);
        if (fd < 0 || !sendTunnel(control, fd)) return 5;
        char byte;
        if (read(control, &byte, 1) != 1 || byte != 'R') return 6;
        if (!configureRoutes(name)) return 7;
        SCDynamicStoreRef dns = temporaryDNS(name);
        if (!dns) return 8;
        alarm(0);
        // Drop administrator privileges before waiting on our owner's liveness pipe.
        if (setgroups(0, NULL) || setgid(gid) || setuid(uid) || geteuid() != uid) return 9;
        if (write(control, "A", 1) == 1) {
            while (read(control, &byte, 1) < 0 && errno == EINTR) {}
        }
        CFRelease(dns);
        close(fd);
        close(control);
    }
    return 0;
}
