// Extract one known member of the supported Hijacked release. The caller
// selects the output file and validates its SHA-256 before using it.
#pragma once
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <zlib.h>

static unsigned hz16(const unsigned char *p) { return p[0] | (unsigned)p[1]<<8; }
static uint32_t hz32(const unsigned char *p) { return hz16(p) | (uint32_t)hz16(p+2)<<16; }

static int hijacked_zip_member(FILE *archive, FILE *dest, long offset, const char *name, uint32_t size) {
    unsigned char header[30], input[32768], output[32768];
    char path[128], expected[128];
    int length=snprintf(expected,sizeof(expected),"zm_hijacked/%s",name);
    if (length<=0 || (size_t)length>=sizeof(path) || fseek(archive,offset,SEEK_SET) ||
        fread(header,1,sizeof(header),archive)!=sizeof(header) || hz32(header)!=0x04034b50 ||
        hz16(header+6)!=0 || hz32(header+22)!=size || hz16(header+26)!=(unsigned)length ||
        fread(path,1,length,archive)!=(size_t)length || memcmp(path,expected,length) ||
        fseek(archive,hz16(header+28),SEEK_CUR)) return 0;
    uint32_t remaining=hz32(header+18), written=0;
    unsigned method=hz16(header+8);
    z_stream stream={0};
    if (method==0 && remaining!=size) return 0;
    if (method!=0 && (method!=8 || inflateInit2(&stream,-MAX_WBITS)!=Z_OK)) return 0;
    int ok=0;
    for (;;) {
        if (!stream.avail_in && remaining) {
            unsigned n=remaining<sizeof(input)?remaining:sizeof(input);
            if (fread(input,1,n,archive)!=n) break;
            remaining-=n;
            stream.next_in=input;
            stream.avail_in=n;
        }
        if (method==0) {
            if (fwrite(input,1,stream.avail_in,dest)!=stream.avail_in) break;
            stream.avail_in=0;
            if (!remaining) { ok=1; break; }
            continue;
        }
        stream.next_out=output;
        stream.avail_out=sizeof(output);
        int status=inflate(&stream,Z_NO_FLUSH);
        unsigned n=sizeof(output)-stream.avail_out;
        if (n>size-written || fwrite(output,1,n,dest)!=n) break;
        written+=n;
        if (status==Z_STREAM_END) { ok=!remaining && !stream.avail_in && written==size; break; }
        if (status!=Z_OK) break;
    }
    if (method==8) inflateEnd(&stream);
    return ok;
}
