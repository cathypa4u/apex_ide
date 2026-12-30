#pragma once
#include <cstdint>
namespace vp {
    struct ComponentConf {};
    struct Block {};
    struct Clock {
        uint64_t cyc = 0;
        uint64_t get_cycles() const { return cyc; }
    };
    struct IoReq {
        uint64_t addr = 0;
        bool is_write = false;
        uint8_t *data = nullptr;
        uint64_t get_addr() const { return addr; }
        bool get_is_write() const { return is_write; }
        uint8_t *get_data() const { return data; }
    };
    enum IoReqStatus { IO_REQ_OK = 0 };
    struct IoSlave {
        IoReqStatus (*meth)(Block *, IoReq *) = nullptr;
        template<typename T> void set_req_meth(T m) { meth = m; }
    };
    struct Component : public Block {
        Clock clock;
        IoSlave *slave = nullptr;
        Component(ComponentConf &) {}
        virtual ~Component() = default;
        void new_slave_port(const char *, IoSlave *s) { slave = s; }
    };
}
