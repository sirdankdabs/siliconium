// Integration test of the packaged Wine 11 BO7 driver. No device or game is opened.
// A synthetic float stream and a real AudioConverter exercise the ring via Wine's
// get_next_packet_size. Inspect indices only, never request a pointer to a packet.
#include <AudioToolbox/AudioToolbox.h>
#include <assert.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stddef.h>
#include <os/lock.h>

typedef struct {
    os_unfair_lock lock;
    uint8_t reserved1[12];
    AudioConverterRef converter;
    double hz;
    uint8_t reserved2[72];
    uint32_t period, capacity, converted_capacity, read_head, held, write_head;
    uint32_t reserved3, cap_capacity, cap_head, incoming;
    uint8_t reserved4[176];
    void *format;
    float *ring, *input, *wrap, *converted;
    uint8_t reserved5[384];
} Fixture;
_Static_assert(offsetof(Fixture,period)==0x68 && offsetof(Fixture,format)==0x140, "BO7 Wine 11 layout");
typedef int (*entry)(void *);
typedef struct { Fixture *stream; int status; unsigned *size; } Query;
static int cases=0, failures=0, wraps=0;
static void run(entry next, unsigned period, unsigned channels, unsigned n, unsigned hz) {
    Fixture f={0};
    unsigned cap=n*period;
    uint16_t fmt[16]={3,channels,hz,0,0,0,4*channels,32};
    AudioStreamBasicDescription desc={.mSampleRate=hz,.mFormatID=kAudioFormatLinearPCM,
        .mFormatFlags=kAudioFormatFlagsNativeFloatPacked,.mFramesPerPacket=1,
        .mBytesPerFrame=channels*4,.mBytesPerPacket=channels*4,.mChannelsPerFrame=channels,.mBitsPerChannel=32};
    assert(!AudioConverterNew(&desc,&desc,&f.converter));
    f.hz=hz; f.format=fmt; f.period=period; f.capacity=cap; f.cap_capacity=cap;
    f.ring=calloc(cap,4*channels); f.input=calloc(cap,4*channels);
    assert(f.ring && f.input);
    for (unsigned head=0;head<n;head++) for(unsigned held=0;held<=n;held++)
    for (unsigned k=0;k<=n-2;k++) {
        f.read_head=head*period;
        f.held=held*period;
        f.write_head=(f.read_head+f.held)%cap;
        f.cap_head=0;
        f.incoming=(k+2)*period;
        unsigned packet=0;
        Query q={&f,-1,&packet};
        assert(!next(&q) && q.status==0);
        unsigned total=held+k;
        unsigned expected=(head + (total>n ? total-n : 0))%n;
        assert(f.held==(total<n?total:n)*period && packet==(total?period:0));
        assert(f.write_head==((head+total)%n)*period);
        if(expected<head) wraps++;
        if(f.read_head!=expected*period || f.read_head>=cap) failures++;
        cases++;
    }
    AudioConverterDispose(f.converter);
    free(f.input); free(f.ring); free(f.wrap); free(f.converted);
}
int main(int argc,char **argv){
    if(argc!=2) return 2;
    void *h=dlopen(argv[1],RTLD_NOW|RTLD_LOCAL);
    if(!h){fprintf(stderr,"%s\n",dlerror());return 3;}
    entry *calls=dlsym(h,"__wine_unix_call_funcs");
    assert(calls!=NULL);
    for (unsigned n=3;n<=16;n++) {
        run(calls[21],480,1,n,48000);
        run(calls[21],480,2,n,48000);
        run(calls[21],441,1,n,44100);
    }
    printf("AudioConverter synthetic cases=%d wrapped=%d index_mismatches=%d\n",cases,wraps,failures);
    return failures?1:0;
}
