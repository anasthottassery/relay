#include "RelayTLSBridge.h"

#include <dispatch/dispatch.h>

void RelayTLSBridgeAddPreSharedKey(
    sec_protocol_options_t options,
    const uint8_t *key,
    size_t keyLength,
    const uint8_t *identity,
    size_t identityLength
) {
    dispatch_data_t keyData = dispatch_data_create(
        key,
        keyLength,
        NULL,
        DISPATCH_DATA_DESTRUCTOR_DEFAULT
    );
    dispatch_data_t identityData = dispatch_data_create(
        identity,
        identityLength,
        NULL,
        DISPATCH_DATA_DESTRUCTOR_DEFAULT
    );
    sec_protocol_options_add_pre_shared_key(options, keyData, identityData);
}
