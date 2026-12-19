// threadcpu <pid> <seconds> <out>: four times a second adds up cpu time per thread (libproc, same user, no task port), so threads
// that come and go count too. Writes a table: totals, groups by name (digits dropped), top threads.
#include <libproc.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <time.h>
#include <mach/mach_time.h>
#define LISTIDS 28   // PROC_PIDLISTTHREADIDS: 64-bit ids, never used twice (the ids of PROC_PIDLISTTHREADS are, and short threads got lost)
#define STEP 0.25
typedef struct { uint64_t id, u, s; double du, ds; char n[64]; int seen; } T;
typedef struct { char n[64]; double u, s; int k; } G;
static T t[65536]; static int nt; static volatile int stop; static void on(int s) { stop = 1; }
static double now(void) { struct timespec a; clock_gettime(CLOCK_MONOTONIC, &a); return a.tv_sec + a.tv_nsec / 1e9; }
static int ct(const void *a, const void *b) { double x = ((T*)a)->du + ((T*)a)->ds, y = ((T*)b)->du + ((T*)b)->ds; return (x < y) - (x > y); }
static int cg(const void *a, const void *b) { double x = ((G*)a)->u + ((G*)a)->s, y = ((G*)b)->u + ((G*)b)->s; return (x < y) - (x > y); }
int main(int c, char **v) {
  if (c < 4) return 2; int pid = atoi(v[1]); double sec = atof(v[2]), t0 = now(), next = t0, end = t0; static uint64_t ids[4096]; long run = 0, blk = 0, ticks = 0, cnt = 0, mx = 0;
  struct proc_taskinfo a, b; signal(SIGTERM, on); signal(SIGINT, on); if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &a, sizeof a) != sizeof a) return 1; b = a;
  for (int first = 1; !stop && now() - t0 <= sec + 0.01; first = 0) { int n = proc_pidinfo(pid, LISTIDS, 0, ids, sizeof ids) / 8; if (n <= 0) break;
    for (int i = 0; i < n; i++) { struct proc_threadinfo f; if (proc_pidinfo(pid, PROC_PIDTHREADID64INFO, ids[i], &f, sizeof f) != sizeof f) continue;
      int j = 0; while (j < nt && t[j].id != ids[i]) j++;
      if (j == nt) { if (nt == 65536) continue; nt++; t[j].id = ids[i]; t[j].u = first ? f.pth_user_time : 0; t[j].s = first ? f.pth_system_time : 0; }
      if (f.pth_user_time >= t[j].u) t[j].du += (f.pth_user_time - t[j].u) / 1e9; if (f.pth_system_time >= t[j].s) t[j].ds += (f.pth_system_time - t[j].s) / 1e9;
      t[j].u = f.pth_user_time; t[j].s = f.pth_system_time; if (f.pth_name[0]) strlcpy(t[j].n, f.pth_name, 64); run += f.pth_run_state == 1; blk += f.pth_run_state == 4; }
    struct proc_taskinfo q; if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &q, sizeof q) == sizeof q) b = q; ticks++; cnt += n; if (n > mx) mx = n;
    end = now(); next += STEP; double w = next - now(); if (w > 0) usleep(w * 1e6); }
  double d = end - t0, U = 0, S = 0; static G g[4096]; int ng = 0; FILE *o = fopen(v[3], "w"); if (!o || !ticks) return 1;
  for (int i = 0; i < nt; i++) { char k[64]; int p = 0; for (char *q = t[i].n; *q; q++) if (!(*q >= '0' && *q <= '9')) k[p++] = *q; k[p] = 0; if (!p) strcpy(k, "(no name)"); U += t[i].du; S += t[i].ds;
    int j = 0; while (j < ng && strcmp(g[j].n, k)) j++; if (j == ng) { if (ng == 4096) continue; strcpy(g[ng++].n, k); } g[j].u += t[i].du; g[j].s += t[i].ds; g[j].k++; }
  mach_timebase_info_data_t tb; mach_timebase_info(&tb); double all = ((b.pti_total_user - a.pti_total_user) + (b.pti_total_system - a.pti_total_system)) * 1.0 * tb.numer / tb.denom / 1e9;
  fprintf(o, "whole process %.1f%%, seen per thread %.1f%% (the rest: threads that ended between two looks)\n", all/d*100, (U+S)/d*100);
  fprintf(o, "over %.0f s: threads %.0f (max %ld, %d seen), user %.1f%% sys %.1f%%, running %.1f, uninterruptible %.1f, context switches %.0f/s, mach calls %.0f/s, unix calls %.0f/s\n", d, 1.0*cnt/ticks, mx, nt, U/d*100, S/d*100, 1.0*run/ticks, 1.0*blk/ticks,
    (uint32_t)(b.pti_csw-a.pti_csw)/d, (uint32_t)(b.pti_syscalls_mach-a.pti_syscalls_mach)/d, (uint32_t)(b.pti_syscalls_unix-a.pti_syscalls_unix)/d);
  qsort(g, ng, sizeof *g, cg); qsort(t, nt, sizeof *t, ct); fprintf(o, "groups (cpu%%, user, sys, threads, name)\n"); for (int i = 0; i < ng && i < 40; i++) fprintf(o, " %6.1f %6.1f %6.1f %4d  %s\n", (g[i].u+g[i].s)/d*100, g[i].u/d*100, g[i].s/d*100, g[i].k, g[i].n);
  fprintf(o, "threads (cpu%%, user, sys, id, name)\n"); for (int i = 0; i < nt && i < 40; i++) fprintf(o, " %6.1f %6.1f %6.1f %llu  %s\n", (t[i].du+t[i].ds)/d*100, t[i].du/d*100, t[i].ds/d*100, t[i].id, t[i].n[0] ? t[i].n : "(no name)"); fclose(o); return 0; }
