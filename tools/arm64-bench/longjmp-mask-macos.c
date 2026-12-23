// Does longjmp (or siglongjmp with a saved mask) on macOS change the signal mask of OTHER threads?
// Thread B blocks SIGUSR1 for itself only, saves that with setjmp/sigsetjmp, unblocks, then jumps back.
// Thread A never touches its mask and reports whether SIGUSR1 is blocked for it afterwards.
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
static volatile int phase;
static void *a(void *x) { sigset_t c; while (phase < 2) usleep(1000); pthread_sigmask(SIG_BLOCK, NULL, &c); printf("  thread A usr1 blocked %d\n", sigismember(&c, SIGUSR1)); phase = 3; return 0; }
static void run(const char *kind) {
  pthread_t t; sigset_t s, c; phase = 0; pthread_create(&t, 0, a, 0); usleep(5000);
  sigemptyset(&s); sigaddset(&s, SIGUSR1); pthread_sigmask(SIG_BLOCK, &s, NULL);
  if (!strcmp(kind, "setjmp")) { static jmp_buf j; if (!setjmp(j)) { pthread_sigmask(SIG_UNBLOCK, &s, NULL); longjmp(j, 1); } }
  else if (!strcmp(kind, "sigsetjmp1")) { static sigjmp_buf j; if (!sigsetjmp(j, 1)) { pthread_sigmask(SIG_UNBLOCK, &s, NULL); siglongjmp(j, 1); } }
  else if (!strcmp(kind, "sigsetjmp0")) { static sigjmp_buf j; if (!sigsetjmp(j, 0)) { pthread_sigmask(SIG_UNBLOCK, &s, NULL); siglongjmp(j, 1); } }
  else if (!strcmp(kind, "_setjmp")) { static jmp_buf j; if (!_setjmp(j)) { pthread_sigmask(SIG_UNBLOCK, &s, NULL); _longjmp(j, 1); } }
  pthread_sigmask(SIG_BLOCK, NULL, &c); printf("%s: thread B usr1 blocked %d\n", kind, sigismember(&c, SIGUSR1));
  phase = 2; pthread_join(t, 0); pthread_sigmask(SIG_UNBLOCK, &s, NULL);
}
int main(void) { run("setjmp"); run("sigsetjmp1"); run("sigsetjmp0"); run("_setjmp"); return 0; }
