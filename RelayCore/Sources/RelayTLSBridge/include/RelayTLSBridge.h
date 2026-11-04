#ifndef RELAY_TLS_BRIDGE_H
#define RELAY_TLS_BRIDGE_H

#include <Security/SecProtocolOptions.h>
#include <stddef.h>
#include <stdint.h>

void RelayTLSBridgeAddPreSharedKey(
    sec_protocol_options_t options,
    const uint8_t *key,
    size_t keyLength,
    const uint8_t *identity,
    size_t identityLength
);

#endif
