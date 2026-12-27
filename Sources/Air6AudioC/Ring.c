#include "Air6AudioC.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE==2 && ATOMIC_INT_LOCK_FREE==2, "requires lock-free atomics");
#define A6_CAP 32768u
#define A6_MASK (A6_CAP - 1u)
struct A6Ring {
    _Atomic uint64_t w, r, cutoff, dropped, starved, played, silent, renderedSignal;
    _Atomic uint32_t target, gain, enabled;
    uint32_t limit, rate;
    bool playout;
    // Only the rendering callback accesses these fields.
    bool started;
    uint32_t stable, burstHold;
    uint64_t previousEnd;
    float last;
    // Each atomic sample carries a position tag, even during forced overwrite.
    _Atomic uint64_t data[A6_CAP];
};
static uint32_t word(float f) {uint32_t b;memcpy(&b,&f,sizeof b);return b;}
static float value(uint32_t b) {float f;memcpy(&f,&b,sizeof f);return f;}
static inline uint64_t load(const _Atomic uint64_t *v) {return atomic_load_explicit(v,memory_order_acquire);}
static inline void store(_Atomic uint64_t *v,uint64_t n){atomic_store_explicit(v,n,memory_order_release);}
static inline void add(_Atomic uint64_t *v,uint64_t n){atomic_fetch_add_explicit(v,n,memory_order_relaxed);}
static uint32_t ms(const A6Ring *p,uint32_t n){return (uint32_t)(((uint64_t)p->rate*n)/1000u);}
A6Ring *a6_new(uint32_t rate,bool playout) {
    if(rate<8000||rate>384000) return NULL;
    A6Ring *p=calloc(1,sizeof(*p));
    if (!p) return NULL;
    p->rate=rate;p->playout=playout;
    p->limit=ms(p,playout?200:80);
    p->target=ms(p,playout?40:20);
    p->gain=word(1);p->enabled=1;
    return p;
}
void a6_free(A6Ring *p) {free(p);}
void a6_flush(A6Ring *p){store(&p->cutoff,load(&p->w));}
void a6_enable(A6Ring *p,bool flag) {
    if(!flag) atomic_store(&p->enabled,0);
    a6_flush(p);
    if(flag) atomic_store(&p->enabled,1);
}
void a6_gain(A6Ring *p,float gain){atomic_store(&p->gain,word(fminf(1,fmaxf(0,gain))));}
void a6_write(A6Ring *p,const float *s,uint32_t n,uint32_t stride) {
    if(!n || !s || !stride || !atomic_load(&p->enabled))return;
    uint64_t pos=load(&p->w);
    for (uint32_t i=(n>A6_CAP ? n-A6_CAP:0);i<n;i++) {
        uint64_t q=pos+i;
        float f=s[(size_t)i*stride];
        atomic_store_explicit(&p->data[q&A6_MASK],(q<<32)|word(isfinite(f)?f:0),memory_order_relaxed);
    }
    store(&p->w,pos+n);
    if(!atomic_load(&p->enabled))a6_flush(p);
}
static inline uint32_t read_samples(A6Ring *p,float *out,uint32_t n,bool playout) {
    uint64_t pos=load(&p->r),cut=load(&p->cutoff),end=load(&p->w);
    bool fade=false;
    if(pos<cut){pos=cut;p->started=false;p->last=0;p->stable=0;}
    if(end<pos)end=pos;
    uint32_t target=atomic_load(&p->target);
    // A 140 ms Wi-Fi burst is a late block of *fresh* audio. Discarding it
    // down to the normal 40 ms target would provoke a second underrun.
    if(playout){
        if(end>p->previousEnd && end-p->previousEnd>ms(p,60))p->burstHold=ms(p,2500);
        else p->burstHold=p->burstHold>n ? p->burstHold-n:0;
        p->previousEnd=end;
    }
    if (end-pos > p->limit) {
        uint32_t retain=target;
        if(playout && n>retain) retain=n>p->limit?p->limit:n;
        add(&p->dropped,end-pos-retain);
        pos=end-retain;
        fade=true;
    }
    // Once the network is stable, reclaim the additional delay in quiet
    // 10 ms blocks. Never discard a speech segment just to approach the target.
    if(playout && p->started && !p->burstHold && end-pos>target+n+ms(p,20)){
        const uint32_t skip=ms(p,10);
        bool quiet=true;
        for(uint32_t i=0;i<skip;i++){
            const uint64_t q=pos+i;
            const uint64_t v=atomic_load_explicit(&p->data[q&A6_MASK],memory_order_relaxed);
            if((uint32_t)(v>>32)!=(uint32_t)q || fabsf(value((uint32_t)v))>0.001f){quiet=false;break;}
        }
        if(quiet){pos+=skip;add(&p->dropped,skip);fade=true;}
    }
    if(playout && !p->started) {
        uint32_t minimum=n>target?n:target;
        if (minimum>p->limit)minimum=p->limit;
        if(end-pos<minimum){store(&p->r,pos);return 0;}
        p->started=true;fade=true;
    }
    uint32_t used=end-pos<n?(uint32_t)(end-pos):n;
    float gain=playout?value(atomic_load(&p->gain)):1;
    bool above=false;
    for(uint32_t j=0;j<used;j++){
        uint64_t q=pos+j;
        uint64_t v=atomic_load_explicit(&p->data[q&A6_MASK],memory_order_relaxed);
        float x=(uint32_t)(v>>32)==(uint32_t)q ? value((uint32_t)v)*gain:0;
        if(fade && j<32 && playout)x=p->last+(x-p->last)*((float)(j+1)/32.f);
        out[j]=x;
        above |= fabsf(x)>0.001f;
    }
    store(&p->r,pos+used);
    if(playout){
        if(used>0)p->last=out[used-1];
        add(&p->played,used);
        if(above)add(&p->renderedSignal,1);
        if(used<n){
            uint32_t tail=n-used<32?n-used:32;
            for(uint32_t k=0;k<tail;k++)out[used+k]=p->last*(1.f-(float)(k+1)/tail);
            add(&p->starved,1);p->started=false;p->last=0;p->stable=0;
            if(target<ms(p,80)) atomic_store(&p->target,target+ms(p,10));
        }else if((p->stable+=n)>=ms(p,5000)){
            p->stable=0;
            if(target>ms(p,40))atomic_store(&p->target,target-ms(p,10));
        }
    }
    return used;
}
uint32_t a6_read(A6Ring *p,float *out,uint32_t n) {
    if(!out || !n || !atomic_load(&p->enabled))return 0;
    return read_samples(p,out,n,false);
}
uint32_t a6_play(A6Ring *p,float *out,uint32_t n) {
    if(!n || !out)return 0;
    memset(out,0,n*sizeof(float));
    if(!atomic_load(&p->enabled))return 0;
    uint32_t got=read_samples(p,out,n,true);
    add(&p->silent,n-got);
    return got;
}
void a6_capture(A6Ring *p,const AudioBufferList *input,uint32_t n) {
    if(!input || !input->mNumberBuffers)return;
    const AudioBuffer *a=&input->mBuffers[0];
    if(!a->mData || !a->mNumberChannels)return;
    uint32_t cap=a->mDataByteSize/(sizeof(float)*a->mNumberChannels);
    a6_write(p,a->mData,n<cap?n:cap,a->mNumberChannels);
}
bool a6_render(A6Ring *p,AudioBufferList *output,uint32_t n){
    if(!output || !output->mNumberBuffers)return true;
    uint32_t used=0;
    for(uint32_t i=0;i<output->mNumberBuffers;i++){
        AudioBuffer *a=&output->mBuffers[i];
        if(!a->mData)continue;
        if(i==0 && a->mNumberChannels==1 && a->mDataByteSize>=n*sizeof(float))used=a6_play(p,a->mData,n);
        else memset(a->mData,0,a->mDataByteSize);
    }
    return used==0;
}
A6Counters a6_counters(A6Ring *p) {
    uint64_t r=load(&p->r),c=load(&p->cutoff),w=load(&p->w);
    if(c>r)r=c;
    uint64_t q=w>r?w-r:0;
    return (A6Counters){w,load(&p->dropped),load(&p->starved),load(&p->played),load(&p->silent),load(&p->renderedSignal),
        (uint32_t)(q>A6_CAP?A6_CAP:q),atomic_load(&p->target)};
}
