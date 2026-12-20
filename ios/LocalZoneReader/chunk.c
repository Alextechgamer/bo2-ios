/* SPDX-License-Identifier: GPL-3.0-only
 * Format/state adapted from pinned OpenAssetTools; see NOTICE.md.
 * Salsa20/20 expressed as indexed quarter rounds, no unaligned word accesses.
 * Streaming extension; original first-chunk source is preserved.
 */
#include "chunk.h"
#include <string.h>
#include <zlib.h>

static const uint8_t pc_key[32] = {
 0x64,0x1d,0x8a,0x2f,0xe3,0x1d,0x3a,0xa6,0x36,0x22,0xbb,0xc9,0xce,0x85,0x87,0x22,
 0x9d,0x42,0xb0,0xf8,0xed,0x9b,0x92,0x41,0x30,0xbf,0x88,0xb6,0x5e,0xdc,0x50,0xbe
};
static uint32_t le32(const uint8_t *p) {
 return (uint32_t)p[0]|((uint32_t)p[1]<<8)|((uint32_t)p[2]<<16)|((uint32_t)p[3]<<24);
}
static uint32_t rol(uint32_t x, unsigned n) { return (x<<n)|(x>>(32-n)); }
static void quarter(uint32_t x[16], unsigned a, unsigned b, unsigned c, unsigned d) {
 x[b]^=rol(x[a]+x[d],7); x[c]^=rol(x[b]+x[a],9);
 x[d]^=rol(x[c]+x[b],13); x[a]^=rol(x[d]+x[c],18);
}
static void salsa(const uint8_t iv[8], const uint8_t *in, uint8_t *out, size_t n) {
 static const uint8_t sigma[]="expand 32-byte k";
 uint32_t s[16]={0}, x[16];
 for(unsigned i=0;i<4;i++) {s[i*5]=le32(sigma+i*4);s[1+i]=le32(pc_key+i*4);s[11+i]=le32(pc_key+16+i*4);}
 s[6]=le32(iv); s[7]=le32(iv+4);
 while(n) {
  memcpy(x,s,sizeof x);
  for(unsigned r=0;r<10;r++) {
   quarter(x,0,4,8,12);quarter(x,5,9,13,1);quarter(x,10,14,2,6);quarter(x,15,3,7,11);
   quarter(x,0,1,2,3);quarter(x,5,6,7,4);quarter(x,10,11,8,9);quarter(x,15,12,13,14);
  }
  for(unsigned i=0;i<16;i++) x[i]+=s[i];
  size_t take=n<64?n:64;
  for(size_t i=0;i<take;i++) out[i]=in[i]^(uint8_t)(x[i/4]>>(8*(i%4)));
  if(++s[8]==0) ++s[9];
  in+=take;out+=take;n-=take;
 }
}
static void sha1_block(uint32_t h[5], const uint8_t p[64]) {
 uint32_t w[80];
 for(unsigned i=0;i<16;i++) w[i]=((uint32_t)p[4*i]<<24)|((uint32_t)p[4*i+1]<<16)|((uint32_t)p[4*i+2]<<8)|p[4*i+3];
 for(unsigned i=16;i<80;i++) w[i]=rol(w[i-3]^w[i-8]^w[i-14]^w[i-16],1);
 uint32_t a=h[0],b=h[1],c=h[2],d=h[3],e=h[4];
 for(unsigned i=0;i<80;i++) {
  uint32_t f,k;
  if(i<20){f=(b&c)|(~b&d);k=0x5a827999u;}
  else if(i<40){f=b^c^d;k=0x6ed9eba1u;}
  else if(i<60){f=(b&c)|(b&d)|(c&d);k=0x8f1bbcdcu;}
  else {f=b^c^d;k=0xca62c1d6u;}
  uint32_t t=rol(a,5)+f+e+k+w[i];e=d;d=c;c=rol(b,30);b=a;a=t;
 }
 h[0]+=a;h[1]+=b;h[2]+=c;h[3]+=d;h[4]+=e;
}
static void sha1(const uint8_t *p,size_t n,uint8_t digest[20]) {
 uint32_t h[5]={0x67452301u,0xefcdab89u,0x98badcfeu,0x10325476u,0xc3d2e1f0u};
 uint64_t bits=(uint64_t)n*8; uint8_t tail[128]={0};
 while(n>=64){sha1_block(h,p);p+=64;n-=64;}
 memcpy(tail,p,n);tail[n]=0x80;
 size_t padded=n<56?64:128;
 for(unsigned i=0;i<8;i++) tail[padded-1-i]=(uint8_t)(bits>>(8*i));
 sha1_block(h,tail);if(padded==128)sha1_block(h,tail+64);
 for(unsigned i=0;i<20;i++)digest[i]=(uint8_t)(h[i/4]>>(24-8*(i%4)));
}
int chunk_init(struct chunk_state *s,const char *zone,size_t len) {
 if(!s||!zone||!len||len>31) return CHUNK_STATE;
 memset(s,0,sizeof *s);
 for(size_t i=0;i<T6_HASH_BYTES;i++)s->hashes[i]=(uint8_t)zone[(i/4)%len];
 return CHUNK_OK;
}
int chunk_decode(struct chunk_state *s,const uint8_t *frame,size_t n,
 uint8_t *out,size_t cap,struct chunk_result *r,uint8_t *clear,size_t clearcap) {
 if(!r)return CHUNK_STATE;
 memset(r,0,sizeof *r);
 if(!s||!frame||!out||!clear||s->next_stream>=4)return CHUNK_STATE;
 unsigned stream=s->next_stream,slot=s->indices[stream];
 if(slot>=200)return CHUNK_STATE;
 if(n<4){r->consumed=n;return CHUNK_TRUNCATED;}
 uint32_t len=le32(frame);r->consumed=4;
 if(!len||len>T6_CHUNK_CAP)return CHUNK_SIZE;
 if((size_t)len>n-4){r->consumed=n;return CHUNK_TRUNCATED;}
 if(cap<T6_CHUNK_CAP||clearcap<len)return CHUNK_CAPACITY;
 /* Stage all writes; failed chunks leave caller state and output untouched. */
 uint8_t plain[T6_CHUNK_CAP],decoded[T6_CHUNK_CAP],digest[20];
 salsa(s->hashes+(slot*4+stream)*20,frame+4,plain,len);
 sha1(plain,len,digest);
 z_stream z;memset(&z,0,sizeof z);
 int status=inflateInit2(&z,-15);r->z_status=status;
 if(status!=Z_OK)return CHUNK_INFLATE;
 z.next_in=plain;z.avail_in=len;z.next_out=decoded;z.avail_out=T6_CHUNK_CAP;
 status=inflate(&z,Z_FULL_FLUSH);
 r->compressed_consumed=z.total_in;r->z_status=status;
 size_t produced=z.total_out;
 inflateEnd(&z);
 if(status!=Z_STREAM_END||r->compressed_consumed!=len)return CHUNK_INFLATE;
 unsigned next=(slot+1)%200;
 for(unsigned i=0;i<20;i++)s->hashes[(next*4+stream)*20+i]^=digest[i];
 s->indices[stream]=next;s->next_stream=(stream+1)%4;
 memcpy(out,decoded,produced);memcpy(clear,plain,len);
 r->consumed=4+(size_t)len;r->produced=produced;
 return CHUNK_OK;
}

