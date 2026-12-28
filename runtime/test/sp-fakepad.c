/* Silver Wine test: pads without hardware. A stand-in for the SDL2 library that winebus loads: it is
 * the real SDL2 plus virtual Xbox pads, as many as the number in the file $SP_FAKEPAD says (no file
 * = 0). The file is read about ten times a second, so pads can come and go while a program runs.
 * $SP_FAKEPAD_MS sets the read interval (default 100). A line "r<n> <seq>"
 * drops every pad and attaches <n> new ones in the same step (once per new <seq>), so the old pad's
 * remove and the new pad's add reach winebus back to back.
 * With $SP_FAKEPAD_MOVE=1 the left stick of every pad moves about every millisecond, so reads get data.
 * Use it on a copy of the Wine folder with a throwaway prefix, never on the installed one.
 * Linux: copy the real library to libSDL2-real.so in an empty folder, then there
 *   patchelf --set-soname libSDL2-real.so libSDL2-real.so
 *   gcc -shared -fPIC -Wl,-soname,libSDL2-2.0.so.0 -o libSDL2-2.0.so.0 sp-fakepad.c libSDL2-real.so -Wl,-rpath,'$ORIGIN'
 *   LD_LIBRARY_PATH=<folder> SP_FAKEPAD=<file> wine sp-padlate.exe
 * macOS: the same with install_name_tool -id @loader_path/libSDL2-real.dylib (sign it again) and
 *   clang -arch x86_64 (arm64 for the arm64 wine) -dynamiclib -o libSDL2-2.0.0.dylib sp-fakepad.c libSDL2-real.dylib */
#include <SDL2/SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static SDL_JoystickID ids[8];
static int count, replug_n = -1;
static long replug_seq, replug_done;

static int wanted(void)
{
    const char *path = getenv("SP_FAKEPAD");
    FILE *f = path ? fopen(path, "r") : NULL;
    int n = 0;
    if (!f) return 0;
    if (fscanf(f, "r%d %ld", &n, &replug_seq) == 2) replug_n = n;
    else if (fscanf(f, "%d", &n) == 1) replug_n = -1;
    else n = count;  /* being written */
    fclose(f);
    return n < 0 ? 0 : n > 8 ? 8 : n;
}

static void update(void)
{
    int n = wanted(), i;

    if (replug_n >= 0 && replug_seq != replug_done)
    {
        replug_done = replug_seq;
        n = replug_n;
        while (count > 0)
        {
            count--;
            for (i = SDL_NumJoysticks() - 1; i >= 0; i--)
                if (SDL_JoystickGetDeviceInstanceID(i) == ids[count]) SDL_JoystickDetachVirtual(i);
        }
    }
    if (replug_n >= 0) n = replug_n;

    while (count < n)
    {
        SDL_VirtualJoystickDesc desc;
        memset(&desc, 0, sizeof(desc));
        desc.version = SDL_VIRTUAL_JOYSTICK_DESC_VERSION;
        desc.type = SDL_JOYSTICK_TYPE_GAMECONTROLLER;
        desc.naxes = SDL_CONTROLLER_AXIS_MAX;
        desc.nbuttons = SDL_CONTROLLER_BUTTON_MAX;
        desc.vendor_id = 0x045e;
        desc.product_id = 0x028e;
        desc.name = "Silver test pad";
        if ((i = SDL_JoystickAttachVirtualEx(&desc)) < 0)
        {
            fprintf(stderr, "sp-fakepad: %s\n", SDL_GetError());
            return;
        }
        ids[count++] = SDL_JoystickGetDeviceInstanceID(i);
    }
    while (count > n)
    {
        count--;
        for (i = SDL_NumJoysticks() - 1; i >= 0; i--)
            if (SDL_JoystickGetDeviceInstanceID(i) == ids[count]) SDL_JoystickDetachVirtual(i);
    }
}

static void move(void)
{
    static Sint16 x;
    SDL_Joystick *joy;
    int i;

    x += 4000;
    for (i = 0; i < count; i++)  /* NULL until winebus has opened it */
        if ((joy = SDL_JoystickFromInstanceID(ids[i]))) SDL_JoystickSetVirtualAxis(joy, SDL_CONTROLLER_AXIS_LEFTX, x);
}

/* winebus calls this in a loop on its SDL thread */
int SDL_WaitEventTimeout(SDL_Event *event, int timeout)
{
    static Uint32 last;
    Uint32 end = SDL_GetTicks() + timeout;

    static int every, moving = -1;
    if (moving < 0) { const char *e = getenv("SP_FAKEPAD_MOVE"); moving = e && atoi(e) > 0; }
    if (!every) { const char *e = getenv("SP_FAKEPAD_MS"); every = e && atoi(e) > 0 ? atoi(e) : 100; }
    if (SDL_GetTicks() - last > (Uint32)every)
    {
        last = SDL_GetTicks();
        update();
    }
    for (;;)
    {
        if (moving) move();
        if (SDL_PollEvent(event)) return 1;
        if ((Sint32)(end - SDL_GetTicks()) <= 0) return 0;
        SDL_Delay(1);
    }
}
