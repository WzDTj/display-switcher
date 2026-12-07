#ifndef CIOAVSERVICE_H
#define CIOAVSERVICE_H

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef CFTypeRef ds_ioavservice_t;

/// Returns true if Apple Silicon IOAVService private IOKit symbols could be resolved at runtime.
bool ds_ioavservice_symbols_available(void);

/// Creates the default IOAVService handle (IOAVServiceCreate).
CF_RETURNS_RETAINED
ds_ioavservice_t _Nullable ds_ioavservice_create(void);

/// Creates an IOAVService handle bound to a specific IORegistry service (IOAVServiceCreateWithService).
CF_RETURNS_RETAINED
ds_ioavservice_t _Nullable ds_ioavservice_create_with_service(io_service_t service);

/// Performs an I2C read via IOAVServiceReadI2C.
IOReturn ds_ioavservice_read_i2c(
    ds_ioavservice_t _Nonnull service,
    uint32_t chipAddress,
    uint32_t offset,
    void * _Nonnull outputBuffer,
    uint32_t outputBufferSize
);

/// Performs an I2C write via IOAVServiceWriteI2C.
IOReturn ds_ioavservice_write_i2c(
    ds_ioavservice_t _Nonnull service,
    uint32_t chipAddress,
    uint32_t offset,
    const void * _Nonnull inputBuffer,
    uint32_t inputBufferSize
);

/// Releases an IOAVService handle created by ds_ioavservice_create*.
void ds_ioavservice_release(ds_ioavservice_t _Nullable service);

#ifdef __cplusplus
}
#endif

#endif /* CIOAVSERVICE_H */
