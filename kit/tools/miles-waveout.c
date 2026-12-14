/* 32-bit WinMM preflight for the Miles 2D provider in CoD and UO.
 * i686-w64-mingw32-gcc -Os -s -Wl,--no-insert-timestamp -o kit/payload/steam/miles-waveout.exe kit/tools/miles-waveout.c -lwinmm
 */
#include <windows.h>
#include <mmsystem.h>
#include <stdio.h>

static MMRESULT open_pcm(DWORD hz)
{
    WAVEFORMATEX pcm = { WAVE_FORMAT_PCM, 2, hz, hz * 4, 4, 16, 0 };
    HWAVEOUT device;
    /* WAVE_FORMAT_QUERY can succeed before the driver creates a stream.
     * Open the default mapper, without playing anything or changing volume. */
    MMRESULT result = waveOutOpen(&device, WAVE_MAPPER, &pcm, 0, 0, CALLBACK_NULL);
    if (result == MMSYSERR_NOERROR) waveOutClose(device);
    printf("waveOutOpen(%lu)=%u\n", hz, result);
    return result;
}

int main(void)
{
    if (open_pcm(44100) == MMSYSERR_NOERROR) return 0;
    Sleep(100);
    if (open_pcm(44100) == MMSYSERR_NOERROR) return 0;
    if (open_pcm(22050) != MMSYSERR_NOERROR) return 1;
    /* A successful open may itself have warmed up a slow endpoint. */
    return open_pcm(44100) == MMSYSERR_NOERROR ? 0 : 22;
}
