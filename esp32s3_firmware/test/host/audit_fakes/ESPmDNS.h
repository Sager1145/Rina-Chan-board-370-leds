#pragma once
struct FakeMdns {
    void end() {}
    bool begin(const char*) { return true; }
    void setInstanceName(const char*) {}
    void addService(const char*, const char*, int) {}
    void addServiceTxt(const char*, const char*, const char*, const char*) {}
};
extern FakeMdns MDNS;
