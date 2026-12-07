#include "CIOAVService.h"

#include <dispatch/dispatch.h>
#include <dlfcn.h>

typedef CFTypeRef (*IOAVServiceCreateFn)(CFAllocatorRef allocator);
typedef CFTypeRef (*IOAVServiceCreateWithServiceFn)(CFAllocatorRef allocator, io_service_t service);
typedef IOReturn (*IOAVServiceReadI2CFn)(CFTypeRef service, uint32_t chipAddress, uint32_t offset, void *outputBuffer, uint32_t outputBufferSize);
typedef IOReturn (*IOAVServiceWriteI2CFn)(CFTypeRef service, uint32_t chipAddress, uint32_t offset, void *inputBuffer, uint32_t inputBufferSize);

static IOAVServiceCreateFn g_create = NULL;
static IOAVServiceCreateWithServiceFn g_create_with_service = NULL;
static IOAVServiceReadI2CFn g_read_i2c = NULL;
static IOAVServiceWriteI2CFn g_write_i2c = NULL;
static bool g_loaded = false;

static void ds_load_symbols(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        void *handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (!handle) {
            handle = RTLD_DEFAULT;
        }
        g_create = (IOAVServiceCreateFn)dlsym(handle, "IOAVServiceCreate");
        g_create_with_service = (IOAVServiceCreateWithServiceFn)dlsym(handle, "IOAVServiceCreateWithService");
        g_read_i2c = (IOAVServiceReadI2CFn)dlsym(handle, "IOAVServiceReadI2C");
        g_write_i2c = (IOAVServiceWriteI2CFn)dlsym(handle, "IOAVServiceWriteI2C");
        g_loaded = (g_create_with_service != NULL && g_read_i2c != NULL && g_write_i2c != NULL);
    });
}

bool ds_ioavservice_symbols_available(void) {
    ds_load_symbols();
    return g_loaded;
}

ds_ioavservice_t _Nullable ds_ioavservice_create(void) {
    ds_load_symbols();
    if (!g_create) {
        return NULL;
    }
    return g_create(kCFAllocatorDefault);
}

ds_ioavservice_t _Nullable ds_ioavservice_create_with_service(io_service_t service) {
    ds_load_symbols();
    if (!g_create_with_service || service == IO_OBJECT_NULL) {
        return NULL;
    }
    return g_create_with_service(kCFAllocatorDefault, service);
}

IOReturn ds_ioavservice_read_i2c(
    ds_ioavservice_t _Nonnull service,
    uint32_t chipAddress,
    uint32_t offset,
    void * _Nonnull outputBuffer,
    uint32_t outputBufferSize
) {
    ds_load_symbols();
    if (!g_read_i2c || !service) {
        return kIOReturnUnsupported;
    }
    return g_read_i2c(service, chipAddress, offset, outputBuffer, outputBufferSize);
}

IOReturn ds_ioavservice_write_i2c(
    ds_ioavservice_t _Nonnull service,
    uint32_t chipAddress,
    uint32_t offset,
    const void * _Nonnull inputBuffer,
    uint32_t inputBufferSize
) {
    ds_load_symbols();
    if (!g_write_i2c || !service) {
        return kIOReturnUnsupported;
    }
    return g_write_i2c(service, chipAddress, offset, (void *)inputBuffer, inputBufferSize);
}

void ds_ioavservice_release(ds_ioavservice_t _Nullable service) {
    if (service) {
        CFRelease(service);
    }
}
