// SPDX-License-Identifier: GPL-3.0-only
// T6 PC SndBank layout from the pinned OAT schema documented in NOTICE.md.
#pragma once
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <utility>
#include <vector>

namespace bo2local {
// A private, relocatable copy of the one localized bank in the pinned Hijacked
// release. Keep 32-bit game pointers separate from native process pointers.
class HijackedEnglishBank {
    static constexpr size_t bankSize = 4756, virtualSize = 1877;
    std::vector<uint8_t> image;
    std::vector<size_t> pointers, strings;
    size_t consumed = 0, virtualPos = 16; // string table, asset entry and insert slot

    uint32_t word(size_t offset) const {
        uint32_t value;
        std::memcpy(&value, image.data()+offset, sizeof value);
        return value;
    }
    void point(size_t field, uint32_t offset) {
        std::memcpy(image.data()+field, &offset, sizeof offset);
        pointers.push_back(field);
    }
    bool take(const std::vector<uint8_t>& source, size_t size, unsigned alignment, size_t& offset) {
        virtualPos = (virtualPos+alignment-1) & ~(size_t(alignment)-1);
        if (virtualPos>virtualSize || size>virtualSize-virtualPos || size>source.size()-consumed) return false;
        offset = bankSize+virtualPos;
        std::memcpy(image.data()+offset, source.data()+consumed, size);
        virtualPos += size;
        consumed += size;
        return true;
    }
    bool stringField(const std::vector<uint8_t>& source, size_t field) {
        const uint32_t marker = word(field);
        if (!marker) return true;
        size_t offset;
        if (marker==UINT32_MAX) {
            auto end = std::find(source.begin()+consumed, source.end(), 0);
            if (end==source.end() || !take(source, size_t(end-(source.begin()+consumed))+1, 1, offset)) return false;
            strings.push_back(offset);
        } else {
            // Serialized offsets are one-based and encode the XBlock in the high bits.
            if ((marker>>29)!=5 || !(marker&0x1fffffff)) return false;
            offset=bankSize+(marker&0x1fffffff)-1;
            if (std::find(strings.begin(), strings.end(), offset)==strings.end()) return false;
        }
        point(field, static_cast<uint32_t>(offset));
        return true;
    }
    bool arrayField(const std::vector<uint8_t>& source,size_t field,size_t size,size_t& offset) {
        if (word(field)!=UINT32_MAX || !take(source,size,4,offset)) return false;
        point(field,static_cast<uint32_t>(offset));
        return true;
    }
    bool load(const std::vector<uint8_t>& source) {
        const uint32_t header[]={6647,0,4756,0,0,0,0,1877,0,0,1,UINT32_MAX,0,0,1,UINT32_MAX,0,9,UINT32_MAX-1};
        if (source.size()!=6687 || std::memcmp(source.data(),header,sizeof header)) return false;
        image.resize(bankSize+virtualSize);
        std::memcpy(image.data(),source.data()+sizeof header,bankSize);
        consumed=sizeof header+bankSize;
        // This bank contains aliases and a loaded-assets name. All other
        // substructures are empty, including the two runtime asset banks.
        if (word(4)!=2 || std::any_of(image.begin()+16,image.begin()+4708,[](uint8_t x){return x!=0;}) ||
            std::any_of(image.begin()+4716,image.begin()+4754,[](uint8_t x){return x!=0;}) ||
            image[4754]!=1 || image[4755]!=0) return false;
        if (word(0)!=UINT32_MAX || !stringField(source,0) ||
            std::strcmp(reinterpret_cast<const char*>(image.data()+word(0)),"mpl_hijacked.english")) return false;
        size_t lists;
        if (!arrayField(source,8,2*20,lists)) return false;
        for (unsigned i=0;i<2;++i) {
            const size_t list=lists+20*i;
            const unsigned count=word(list+12);
            size_t aliases;
            if (count!=(i==0?4u:6u) || word(list)!=UINT32_MAX || !stringField(source,list) ||
                !arrayField(source,list+8,count*96,aliases)) return false;
            for (unsigned j=0;j<count;++j) {
                const size_t alias=aliases+j*96;
                for (size_t member : {0u,8u,12u,20u})
                    if (!stringField(source,alias+member)) return false;
                if (word(alias)!=word(list) || word(alias+4)!=word(list+4) || !word(alias+20)) return false;
            }
        }
        size_t index;
        if (!arrayField(source,12,8,index) || !stringField(source,4708) || !stringField(source,4712)) return false;
        return consumed==source.size() && virtualPos==virtualSize;
    }
public:
    static bool create(const std::vector<uint8_t>& source, HijackedEnglishBank& result) {
        HijackedEnglishBank bank;
        if (!bank.load(source)) return false;
        result=std::move(bank);
        return true;
    }
    size_t size() const { return image.size(); }
    bool materialize(uint32_t guestBase, std::vector<uint8_t>& output) const {
        if (image.empty() || !guestBase || guestBase%4 || image.size()>UINT32_MAX-guestBase) return false;
        auto copy=image;
        for (size_t field : pointers) {
            const uint32_t address=guestBase+word(field);
            std::memcpy(copy.data()+field,&address,sizeof address);
        }
        output.swap(copy);
        return true;
    }
};
}
