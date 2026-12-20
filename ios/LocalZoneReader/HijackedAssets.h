// SPDX-License-Identifier: GPL-3.0-only
#pragma once
#include <cstdint>
#include <cstring>
#include <map>
#include <string>
#include <vector>

namespace bo2local {
class HijackedAssets {
public:
    using Key = std::pair<uint32_t,std::string>;
    std::map<Key,uint32_t> roots;
    // Called only after validating the signed resource against its pinned digest.
    bool load(const uint8_t* data, size_t size) {
        if (!data || size < 24 || std::memcmp(data,"HZA1",4)) return false;
        const uint32_t bytes = word(data+4), relocations = word(data+8), rootCount = word(data+12);
        const uint32_t refCount = word(data+16), stringCount = word(data+20);
        if (bytes < 4 || 24ull+bytes+4ull*relocations+12ull*(uint64_t(rootCount)+refCount)+8ull*stringCount > size)
            return false;
        HijackedAssets next;
        next.image.assign(data+24,data+24+bytes);
        size_t pos = 24ull+bytes;
        auto take = [&](uint32_t& value) {
            if (size-pos < 4) return false;
            value = word(data+pos); pos += 4;
            return true;
        };
        auto text = [&](std::string& value) {
            uint32_t length;
            if (!take(length) || length > size-pos || std::memchr(data+pos,0,length)) return false;
            value.assign(reinterpret_cast<const char*>(data+pos),length);
            pos += length;
            return true;
        };
        for (uint32_t i=0; i<relocations; ++i) {
            uint32_t f;
            if (!take(f) || f>bytes-4 || word(next.image.data()+f)>=bytes) return false;
            next.pointers.push_back(f);
        }
        for (uint32_t i=0; i<rootCount; ++i) {
            uint32_t offset,type; std::string name;
            if (!take(offset) || offset>=bytes || !take(type) || !text(name) || name.empty() ||
                !next.roots.emplace(Key{type,name},offset).second) return false;
        }
        for (uint32_t i=0; i<refCount; ++i) {
            uint32_t field,type; std::string name;
            if (!take(field) || field>bytes-4 || word(next.image.data()+field) ||
                !take(type) || !text(name) || name.empty()) return false;
            next.assets.push_back({field,{type,std::move(name)}});
        }
        for (uint32_t i=0; i<stringCount; ++i) {
            uint32_t field; std::string name;
            if (!take(field) || field>bytes-2 || next.image[field] || next.image[field+1] || !text(name))
                return false;
            next.strings.emplace_back(field,std::move(name));
        }
        if (pos!=size) return false;
        *this=std::move(next);
        return true;
    }
    size_t imageSize() const { return image.size(); }

    // A stock registrar can return a pooled header distinct from the input.
    // Redirect references in the guest image before registering their owners.
    template<class Write>
    void rebind(const std::map<Key,uint32_t>& registered, Write write) const {
        for (const auto& [field,key]:assets) {
            const auto it=registered.find(key);
            if (it!=registered.end()) write(field,it->second);
        }
    }

    // Resolve every handle before mutating the staging image. Transfer its
    // storage to the caller on success; failures leave it available for retry.
    template<class Lookup, class Intern>
    bool takeMaterialized(uint32_t base, Lookup lookup, Intern intern, std::vector<uint8_t>& result) {
        if (!base || (base & 127) || image.empty() || image.size()>UINT32_MAX-base) return false;
        std::map<Key,uint32_t> external;
        for (const auto& [field,key]:assets) {
            if (roots.count(key)) continue;
            auto [entry,fresh]=external.emplace(key,0);
            if (fresh) {
                const auto& name=key.second;
                entry->second=lookup(key.first,name.c_str()+(name.front()==','));
                if (!entry->second) return false;
            }
        }
        std::map<std::string,uint32_t> ids;
        for (const auto& [field,name]:strings) {
            auto [entry,fresh]=ids.emplace(name,0);
            if (fresh) {
                entry->second=intern(name.c_str());
                if (!entry->second || entry->second>UINT16_MAX) return false;
            }
        }
        auto write=[&](uint32_t field,uint32_t value){ std::memcpy(image.data()+field,&value,4); };
        for (auto field:pointers) write(field,base+word(image.data()+field));
        for (const auto& [field,key]:assets) {
            auto root=roots.find(key);
            write(field,root!=roots.end() ? base+root->second : external.at(key));
        }
        for (const auto& [field,name]:strings) {
            const auto id=static_cast<uint16_t>(ids.at(name));
            std::memcpy(image.data()+field,&id,2);
        }
        result=std::move(image);
        return true;
    }
private:
    static uint32_t word(const uint8_t* at) { uint32_t v; std::memcpy(&v,at,4); return v; }
    std::vector<uint8_t> image;
    std::vector<uint32_t> pointers;
    std::vector<std::pair<uint32_t,Key>> assets;
    std::vector<std::pair<uint32_t,std::string>> strings;
};
}
