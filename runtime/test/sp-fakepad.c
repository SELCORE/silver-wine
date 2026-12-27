/* Silver Wine test: pads without hardware. A stand-in for the SDL2 library that winebus loads: it is
 * the real SDL2 plus virtual Xbox pads, as many as the number in the file $SP_FAKEPAD says (no file
 * = 0). The file is read about ten times a second, so pads can come and go while a program runs.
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
static int count;

static int wanted(void)
{
    const char *path = getenv("SP_FAKEPAD");
    FILE *f = path ? fopen(path, "r") : NULL;
    int n = 0;
    if (!f) return 0;
    if (fscanf(f, "%d", &n) != 1) n = count;  /* being written */
    fclose(f);
    return n < 0 ? 0 : n > 8 ? 8 : n;
}

static void update(void)
{
    int n = wanted(), i;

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

/* winebus calls this in a loop on its SDL thread */
int SDL_WaitEventTimeout(SDL_Event *event, int timeout)
{
    static Uint32 last;
    Uint32 end = SDL_GetTicks() + timeout;

    if (SDL_GetTicks() - last > 100)
    {
        last = SDL_GetTicks();
        update();
    }
    for (;;)
    {
        if (SDL_PollEvent(event)) return 1;
        if ((Sint32)(end - SDL_GetTicks()) <= 0) return 0;
        SDL_Delay(1);
    }
}
