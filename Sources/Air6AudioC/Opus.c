#include "Air6AudioC.h"
#include <stdlib.h>
#include <string.h>
#ifdef A6_TRIAL
#include "/opt/homebrew/opt/opus/include/opus/opus.h"
struct A6Codec {OpusEncoder *e; OpusDecoder *d;};
void a6_codec_free(A6Codec *p){
    if(!p)return;
    if(p->e)opus_encoder_destroy(p->e);
    if(p->d)opus_decoder_destroy(p->d);
    free(p);
}
A6Codec *a6_codec_new(void){
    int err=0;
    A6Codec *p=calloc(1,sizeof *p);
    if(!p)return NULL;
    p->e=opus_encoder_create(16000,1,OPUS_APPLICATION_VOIP,&err);
    if(!p->e||err)goto fail;
    p->d=opus_decoder_create(16000,1,&err);
    if(!p->d||err||opus_encoder_ctl(p->e,OPUS_SET_BITRATE(24000))||
       opus_encoder_ctl(p->e,OPUS_SET_VBR(0))||opus_encoder_ctl(p->e,OPUS_SET_COMPLEXITY(5)))goto fail;
    return p;
fail:
    a6_codec_free(p);return NULL;
}
bool a6_opus_send(A6Codec *p,const uint8_t *raw,uint8_t *out){
    opus_int16 f[320]; if(!p||!raw||!out)return false;
    memcpy(f,raw,sizeof f); return opus_encode(p->e,f,320,out,60)==60;
}
bool a6_opus_recv(A6Codec *p,const uint8_t *packet,uint8_t *raw){
    opus_int16 f[320]; if(!p||!packet||!raw||opus_decode(p->d,packet,60,f,320,0)!=320)return false;
    memcpy(raw,f,sizeof f); return true;
}
#else
A6Codec *a6_codec_new(void){return NULL;}
void a6_codec_free(A6Codec *p){(void)p;}
bool a6_opus_send(A6Codec *p,const uint8_t *x,uint8_t *y){return false;}
bool a6_opus_recv(A6Codec *p,const uint8_t *x,uint8_t *y){return false;}
#endif
