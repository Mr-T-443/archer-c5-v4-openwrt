/*
 * wan-led-watch: Ultra-lightweight intelligent internet quality & outage LED monitor
 * Target: TP-Link Archer C5 v4 (OpenWrt, ramips/mt7620, orange:wan + green:wan)
 *
 * Design:
 *   - Pure raw ICMP socket (zero fork/exec, zero heap allocs in loop, zero flash writes)
 *   - Kernel-driven hardware timer blinking (zero userspace blink loop)
 *   - Multi-anycast lazy quorum (1.1.1.1 primary; 8.8.8.8 / 9.9.9.9 only on anomaly)
 *   - Hysteresis debouncing + adaptive polling intervals
 *
 * LED states:
 *   - OK       : orange:wan OFF, green:wan restored to switch1 (port_mask 0x10)
 *   - DEGRADED : green:wan muted, orange:wan fast blink (~8.3 Hz: 60ms on / 60ms off)
 *   - DOWN     : green:wan muted, orange:wan steady 2 Hz blink (250ms on / 250ms off)
 */

#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/ip.h>
#include <netinet/ip_icmp.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

#define LED_ORANGE_DIR "/sys/class/leds/orange:wan"
#define LED_GREEN_DIR  "/sys/class/leds/green:wan"
#define STATE_TMP_FILE "/tmp/wan-led-watch.state"

enum net_state {
    STATE_UNKNOWN  = -1,
    STATE_OK       = 0,
    STATE_DEGRADED = 1,
    STATE_DOWN     = 2
};

struct config {
    const char *primary_ip;
    const char *secondary_ip;
    const char *tertiary_ip;
    const char *fallback_gw;
    int count;
    int timeout_ms;
    int spacing_ms;
    int degraded_loss_pct;
    int degraded_rtt_ms;
    int degraded_jitter_ms;
    int degraded_max_rtt_ms;
    int ok_interval_s;
    int alert_interval_s;
    int confirm_interval_s;
    int strikes;
    int down_on_ms;
    int down_off_ms;
    int fast_on_ms;
    int fast_off_ms;
    bool once;
    bool demo;
    bool foreground;
};

struct probe_res {
    int sent;
    int recvd;
    int loss_pct;
    int min_ms;
    int avg_ms;
    int max_ms;
    int jitter_ms;
};

static volatile sig_atomic_t g_stop = 0;

static void on_signal(int sig) {
    (void)sig;
    g_stop = 1;
}

static const char *state_name(enum net_state st) {
    switch (st) {
        case STATE_OK:       return "OK";
        case STATE_DEGRADED: return "DEGRADED";
        case STATE_DOWN:     return "DOWN";
        default:             return "UNKNOWN";
    }
}

static int64_t now_us(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000LL + ts.tv_nsec / 1000LL;
}

static void sleep_ms_interruptible(int ms) {
    while (ms > 0 && !g_stop) {
        int chunk = ms > 250 ? 250 : ms;
        struct timespec req = {
            .tv_sec = chunk / 1000,
            .tv_nsec = (long)(chunk % 1000) * 1000000L
        };
        nanosleep(&req, NULL);
        ms -= chunk;
    }
}

static uint16_t icmp_checksum(const void *data, size_t len) {
    const uint16_t *p = (const uint16_t *)data;
    uint32_t sum = 0;
    while (len > 1) {
        sum += *p++;
        len -= 2;
    }
    if (len == 1) {
        sum += *(const uint8_t *)p;
    }
    while (sum >> 16) {
        sum = (sum & 0xffffU) + (sum >> 16);
    }
    return (uint16_t)(~sum);
}

static int write_sysfs(const char *path, const char *val) {
    int fd = open(path, O_WRONLY);
    if (fd < 0) {
        return -1;
    }
    size_t len = strlen(val);
    ssize_t wr = write(fd, val, len);
    int saved = errno;
    close(fd);
    errno = saved;
    return (wr == (ssize_t)len) ? 0 : -1;
}

static int write_sysfs_retry(const char *path, const char *val) {
    for (int i = 0; i < 6; i++) {
        if (write_sysfs(path, val) == 0) {
            return 0;
        }
        struct timespec req = { .tv_sec = 0, .tv_nsec = 15000000L };
        nanosleep(&req, NULL);
    }
    return -1;
}

static void set_led_state(const struct config *cfg, enum net_state st) {
    char num[16];

    if (st == STATE_OK) {
        write_sysfs(LED_ORANGE_DIR "/trigger", "none");
        write_sysfs(LED_ORANGE_DIR "/brightness", "0");
        if (write_sysfs(LED_GREEN_DIR "/trigger", "switch1") == 0) {
            write_sysfs_retry(LED_GREEN_DIR "/port_mask", "0x10");
        }
        return;
    }

    /* Mute green:wan so orange:wan is crisp and not muddy yellow */
    write_sysfs(LED_GREEN_DIR "/trigger", "none");
    write_sysfs(LED_GREEN_DIR "/brightness", "0");

    /* Reset then enable kernel hardware timer trigger on orange:wan */
    write_sysfs(LED_ORANGE_DIR "/trigger", "timer");
    int on_ms  = (st == STATE_DEGRADED) ? cfg->fast_on_ms  : cfg->down_on_ms;
    int off_ms = (st == STATE_DEGRADED) ? cfg->fast_off_ms : cfg->down_off_ms;

    snprintf(num, sizeof(num), "%d", on_ms);
    write_sysfs_retry(LED_ORANGE_DIR "/delay_on", num);
    snprintf(num, sizeof(num), "%d", off_ms);
    write_sysfs_retry(LED_ORANGE_DIR "/delay_off", num);
}

static void write_state_file(enum net_state st, const char *detail) {
    int fd = open(STATE_TMP_FILE ".tmp", O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        return;
    }
    time_t now = time(NULL);
    char buf[384];
    int n = snprintf(buf, sizeof(buf), "state=%s ts=%ld detail=%s\n",
                     state_name(st), (long)now, detail ? detail : "");
    if (n > 0) {
        ssize_t unused = write(fd, buf, (size_t)n);
        (void)unused;
    }
    close(fd);
    rename(STATE_TMP_FILE ".tmp", STATE_TMP_FILE);
}

static bool detect_default_gw(char *out, size_t out_len, const char *fallback) {
    FILE *f = fopen("/proc/net/route", "r");
    if (f) {
        char line[256];
        /* skip header */
        if (fgets(line, sizeof(line), f)) {
            while (fgets(line, sizeof(line), f)) {
                char iface[32];
                unsigned long dest = 1, gw = 0;
                if (sscanf(line, "%31s %lx %lx", iface, &dest, &gw) == 3 && dest == 0 && gw != 0) {
                    struct in_addr addr = { .s_addr = (uint32_t)gw };
                    if (inet_ntop(AF_INET, &addr, out, (socklen_t)out_len)) {
                        fclose(f);
                        return true;
                    }
                }
            }
        }
        fclose(f);
    }
    snprintf(out, out_len, "%s", fallback);
    return false;
}

static struct probe_res probe_icmp(int sock, uint16_t ident, uint16_t *seq_io,
                                   const char *ip_str, int count, int timeout_ms, int spacing_ms) {
    struct probe_res res;
    memset(&res, 0, sizeof(res));
    res.sent = count;
    res.loss_pct = 100;

    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET;
    if (inet_pton(AF_INET, ip_str, &dst.sin_addr) != 1) {
        return res;
    }

    int64_t sum_us = 0;
    int64_t min_us = -1;
    int64_t max_us = 0;

    /* Drain any stale packets sitting in the raw socket buffer */
    uint8_t drain[512];
    while (recv(sock, drain, sizeof(drain), MSG_DONTWAIT) > 0) {}

    for (int i = 0; i < count && !g_stop; i++) {
        uint16_t seq = (*seq_io)++;
        struct {
            struct icmphdr hdr;
            uint32_t magic;
            uint32_t seq_copy;
            int64_t  ts_us;
        } __attribute__((packed)) pkt;

        int64_t t_send = now_us();
        memset(&pkt, 0, sizeof(pkt));
        pkt.hdr.type = ICMP_ECHO;
        pkt.hdr.code = 0;
        pkt.hdr.un.echo.id = htons(ident);
        pkt.hdr.un.echo.sequence = htons(seq);
        pkt.magic = htonl(0x574c4544U); /* "WLED" */
        pkt.seq_copy = htonl((uint32_t)seq);
        pkt.ts_us = t_send;
        pkt.hdr.checksum = icmp_checksum(&pkt, sizeof(pkt));

        if (sendto(sock, &pkt, sizeof(pkt), 0, (struct sockaddr *)&dst, sizeof(dst)) < 0) {
            /* ENETUNREACH / EHOSTUNREACH means immediate failure for this packet */
            if (i + 1 < count) {
                sleep_ms_interruptible(spacing_ms);
            }
            continue;
        }

        int64_t deadline = t_send + (int64_t)timeout_ms * 1000LL;
        bool got_reply = false;

        while (!g_stop) {
            int64_t rem_us = deadline - now_us();
            if (rem_us <= 0) {
                break;
            }
            int poll_ms = (int)((rem_us + 999LL) / 1000LL);
            if (poll_ms > 200) {
                poll_ms = 200;
            }
            struct pollfd pfd = { .fd = sock, .events = POLLIN };
            int pr = poll(&pfd, 1, poll_ms);
            if (pr < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (pr == 0) {
                continue;
            }

            uint8_t rbuf[512];
            struct sockaddr_in from;
            socklen_t from_len = sizeof(from);
            ssize_t n = recvfrom(sock, rbuf, sizeof(rbuf), MSG_DONTWAIT,
                                 (struct sockaddr *)&from, &from_len);
            if (n < 28) {
                continue;
            }
            if (from.sin_addr.s_addr != dst.sin_addr.s_addr) {
                continue;
            }
            int ihl = (rbuf[0] & 0x0f) * 4;
            if (ihl < 20 || n < ihl + (ssize_t)sizeof(struct icmphdr)) {
                continue;
            }
            const struct icmphdr *rh = (const struct icmphdr *)(rbuf + ihl);
            if (rh->type == ICMP_ECHOREPLY &&
                ntohs(rh->un.echo.id) == ident &&
                ntohs(rh->un.echo.sequence) == seq) {
                int64_t rtt_us = now_us() - t_send;
                if (rtt_us < 0) rtt_us = 0;
                res.recvd++;
                sum_us += rtt_us;
                if (min_us < 0 || rtt_us < min_us) min_us = rtt_us;
                if (rtt_us > max_us) max_us = rtt_us;
                got_reply = true;
                break;
            }
        }

        if (i + 1 < count && !g_stop) {
            int64_t elapsed_ms = (now_us() - t_send) / 1000LL;
            if (got_reply && elapsed_ms < spacing_ms) {
                sleep_ms_interruptible((int)(spacing_ms - elapsed_ms));
            }
        }
    }

    res.loss_pct = (res.sent > 0) ? ((res.sent - res.recvd) * 100) / res.sent : 100;
    if (res.recvd > 0) {
        res.min_ms    = (int)((min_us + 500LL) / 1000LL);
        res.max_ms    = (int)((max_us + 500LL) / 1000LL);
        res.avg_ms    = (int)(((sum_us / res.recvd) + 500LL) / 1000LL);
        res.jitter_ms = (int)(((max_us - min_us) + 500LL) / 1000LL);
    }
    return res;
}

static bool res_is_clean(const struct config *cfg, const struct probe_res *r) {
    if (r->recvd == 0) return false;
    if (r->loss_pct >= cfg->degraded_loss_pct) return false;
    if (r->avg_ms >= cfg->degraded_rtt_ms) return false;
    if (r->jitter_ms >= cfg->degraded_jitter_ms) return false;
    if (r->max_ms >= cfg->degraded_max_rtt_ms) return false;
    return true;
}

static enum net_state evaluate_internet(int sock, uint16_t ident, uint16_t *seq_io,
                                        const struct config *cfg, char *detail, size_t dlen) {
    struct probe_res p1 = probe_icmp(sock, ident, seq_io, cfg->primary_ip,
                                     cfg->count, cfg->timeout_ms, cfg->spacing_ms);
    if (g_stop) {
        return STATE_UNKNOWN;
    }

    if (res_is_clean(cfg, &p1)) {
        snprintf(detail, dlen, "%s loss=%d%% avg=%dms jit=%dms max=%dms",
                 cfg->primary_ip, p1.loss_pct, p1.avg_ms, p1.jitter_ms, p1.max_ms);
        return STATE_OK;
    }

    /* Primary had loss/latency/jitter: verify with secondary to avoid single-provider false alarms */
    struct probe_res p2 = probe_icmp(sock, ident, seq_io, cfg->secondary_ip,
                                     cfg->count, cfg->timeout_ms, cfg->spacing_ms);
    if (g_stop) {
        return STATE_UNKNOWN;
    }

    if (p1.recvd == 0 && p2.recvd == 0) {
        /* Confirm full outage with 2-packet tertiary check + gateway diagnostic */
        struct probe_res p3 = probe_icmp(sock, ident, seq_io, cfg->tertiary_ip,
                                         2, cfg->timeout_ms, cfg->spacing_ms);
        if (p3.recvd == 0) {
            char gw_ip[32];
            detect_default_gw(gw_ip, sizeof(gw_ip), cfg->fallback_gw);
            struct probe_res gw = probe_icmp(sock, ident, seq_io, gw_ip, 1, 500, 100);
            snprintf(detail, dlen, "%s/%s/%s 100%% loss (gw %s=%s)",
                     cfg->primary_ip, cfg->secondary_ip, cfg->tertiary_ip,
                     gw_ip, gw.recvd > 0 ? "up" : "down");
            return STATE_DOWN;
        }
        snprintf(detail, dlen, "%s & %s 100%% loss, %s avg=%dms loss=%d%%",
                 cfg->primary_ip, cfg->secondary_ip, cfg->tertiary_ip, p3.avg_ms, p3.loss_pct);
        return STATE_DEGRADED;
    }

    if (res_is_clean(cfg, &p2)) {
        snprintf(detail, dlen, "%s anomaly(loss=%d%% avg=%dms) ignored; %s clean(avg=%dms jit=%dms)",
                 cfg->primary_ip, p1.loss_pct, p1.avg_ms, cfg->secondary_ip, p2.avg_ms, p2.jitter_ms);
        return STATE_OK;
    }

    snprintf(detail, dlen, "%s(loss=%d%% avg=%dms jit=%dms) %s(loss=%d%% avg=%dms jit=%dms)",
             cfg->primary_ip, p1.loss_pct, p1.avg_ms, p1.jitter_ms,
             cfg->secondary_ip, p2.loss_pct, p2.avg_ms, p2.jitter_ms);
    return STATE_DEGRADED;
}

static void usage(const char *prog) {
    fprintf(stderr,
        "Usage: %s [options]\n"
        "  -p IP    Primary ICMP target (default: 1.1.1.1)\n"
        "  -s IP    Secondary quorum target (default: 8.8.8.8)\n"
        "  -t IP    Tertiary outage quorum target (default: 9.9.9.9)\n"
        "  -r MS    Degraded avg RTT threshold ms (default: 100)\n"
        "  -j MS    Degraded jitter (max-min) threshold ms (default: 60)\n"
        "  -m MS    Degraded single-packet spike threshold ms (default: 200)\n"
        "  -l PCT   Degraded packet loss threshold %% (default: 25)\n"
        "  -i SEC   Poll interval when OK (default: 20)\n"
        "  -a SEC   Poll interval when DEGRADED/DOWN (default: 6)\n"
        "  -k N     Consecutive strikes required to switch state (default: 2)\n"
        "  -1       Run single probe and print metrics (does not touch LEDs)\n"
        "  -D       Demo all 3 LED states (fast blink -> 2Hz blink -> OK)\n"
        "  -f       Foreground mode (also log transitions to stderr)\n",
        prog);
}

int main(int argc, char **argv) {
    struct config cfg = {
        .primary_ip          = "1.1.1.1",
        .secondary_ip        = "8.8.8.8",
        .tertiary_ip         = "9.9.9.9",
        .fallback_gw         = "192.168.1.1",
        .count               = 4,
        .timeout_ms          = 900,
        .spacing_ms          = 150,
        .degraded_loss_pct   = 25,
        .degraded_rtt_ms     = 100,
        .degraded_jitter_ms  = 60,
        .degraded_max_rtt_ms = 200,
        .ok_interval_s       = 20,
        .alert_interval_s    = 6,
        .confirm_interval_s  = 3,
        .strikes             = 2,
        .down_on_ms          = 250, /* 2 Hz */
        .down_off_ms         = 250,
        .fast_on_ms          = 60,  /* ~8.3 Hz */
        .fast_off_ms         = 60,
        .once                = false,
        .demo                = false,
        .foreground          = false
    };

    int opt;
    while ((opt = getopt(argc, argv, "p:s:t:r:j:m:l:i:a:k:1Dfh")) != -1) {
        switch (opt) {
            case 'p': cfg.primary_ip = optarg; break;
            case 's': cfg.secondary_ip = optarg; break;
            case 't': cfg.tertiary_ip = optarg; break;
            case 'r': cfg.degraded_rtt_ms = atoi(optarg); break;
            case 'j': cfg.degraded_jitter_ms = atoi(optarg); break;
            case 'm': cfg.degraded_max_rtt_ms = atoi(optarg); break;
            case 'l': cfg.degraded_loss_pct = atoi(optarg); break;
            case 'i': cfg.ok_interval_s = atoi(optarg); break;
            case 'a': cfg.alert_interval_s = atoi(optarg); break;
            case 'k': cfg.strikes = atoi(optarg); break;
            case '1': cfg.once = true; break;
            case 'D': cfg.demo = true; break;
            case 'f': cfg.foreground = true; break;
            default:
                usage(argv[0]);
                return (opt == 'h') ? 0 : 2;
        }
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_signal;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    if (cfg.demo) {
        printf("DEMO: DEGRADED (fast ~8.3 Hz orange blink, 60ms/60ms) for 3s...\n");
        fflush(stdout);
        set_led_state(&cfg, STATE_DEGRADED);
        sleep_ms_interruptible(3000);

        printf("DEMO: DOWN (steady 2 Hz orange blink, 250ms/250ms) for 3s...\n");
        fflush(stdout);
        set_led_state(&cfg, STATE_DOWN);
        sleep_ms_interruptible(3000);

        printf("DEMO: OK (orange OFF, green:wan restored to switch1 0x10)\n");
        fflush(stdout);
        set_led_state(&cfg, STATE_OK);
        return 0;
    }

    int sock = socket(AF_INET, SOCK_RAW, IPPROTO_ICMP);
    if (sock < 0) {
        perror("socket(AF_INET, SOCK_RAW, IPPROTO_ICMP)");
        return 1;
    }

    uint16_t ident = (uint16_t)(getpid() & 0xffff);
    uint16_t seq = 1;
    char detail[256];

    if (cfg.once) {
        enum net_state st = evaluate_internet(sock, ident, &seq, &cfg, detail, sizeof(detail));
        printf("state=%s %s\n", state_name(st), detail);
        close(sock);
        return 0;
    }

    openlog("wan-led-watch", LOG_PID, LOG_DAEMON);
    syslog(LOG_INFO,
           "started (targets=%s,%s,%s degraded: loss>=%d%% avg>=%dms jit>=%dms max>=%dms poll=%ds/%ds strikes=%d)",
           cfg.primary_ip, cfg.secondary_ip, cfg.tertiary_ip,
           cfg.degraded_loss_pct, cfg.degraded_rtt_ms, cfg.degraded_jitter_ms, cfg.degraded_max_rtt_ms,
           cfg.ok_interval_s, cfg.alert_interval_s, cfg.strikes);

    enum net_state current = STATE_OK;
    enum net_state pending = STATE_OK;
    int pending_hits = 0;

    set_led_state(&cfg, STATE_OK);
    write_state_file(STATE_OK, "initializing");

    while (!g_stop) {
        enum net_state measured = evaluate_internet(sock, ident, &seq, &cfg, detail, sizeof(detail));
        if (g_stop || measured == STATE_UNKNOWN) {
            break;
        }

        if (measured == current) {
            pending = current;
            pending_hits = 0;
            write_state_file(current, detail);
        } else {
            if (measured == pending) {
                pending_hits++;
            } else {
                pending = measured;
                pending_hits = 1;
            }
            if (pending_hits >= cfg.strikes) {
                syslog(LOG_NOTICE, "state %s -> %s (%s)",
                       state_name(current), state_name(measured), detail);
                if (cfg.foreground) {
                    fprintf(stderr, "wan-led-watch: %s -> %s (%s)\n",
                            state_name(current), state_name(measured), detail);
                }
                current = measured;
                pending_hits = 0;
                set_led_state(&cfg, current);
                write_state_file(current, detail);
            }
        }

        int wait_s = (pending_hits > 0) ? cfg.confirm_interval_s
                   : (current == STATE_OK) ? cfg.ok_interval_s
                   : cfg.alert_interval_s;
        sleep_ms_interruptible(wait_s * 1000);
    }

    /* Restore normal LED state cleanly on exit */
    set_led_state(&cfg, STATE_OK);
    syslog(LOG_INFO, "stopped; restored orange:wan=off and green:wan=switch1(0x10)");
    closelog();
    close(sock);
    return 0;
}
