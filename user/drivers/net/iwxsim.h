/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
#ifndef KOSMOS_DRIVERS_NET_IWXSIM_H
#define KOSMOS_DRIVERS_NET_IWXSIM_H

/*
 * The AX201's firmware in software (`docs/wifi.md` W8g): it reads commands
 * as the chip reads them off the command queue and writes its answers and
 * notifications as the chip writes them into a receive buffer. Only the
 * protocol is here. The registers and the DMA can only be proved on a T14.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define IWXSIM_RX_BYTES    4096u        /* one receive buffer */

struct iwxsim {
    bool     nvm_v4;                    /* answer NVM_GET_INFO at version 4 */
    bool     lar;                       /* the NVM says LAR is on */
    uint8_t  tx_chains;
    uint8_t  refuse_code;               /* a command answered as failed, or 0 */
    uint16_t mcc;                       /* the country it answers MCC_UPDATE with */
    uint32_t strap[2];                  /* the MAC address's two CSR words */

    unsigned commands;                  /* commands read */
    uint8_t  last_group, last_code;
    uint8_t  soc_flags;                 /* what SOC_CONFIGURATION said */
    uint32_t tx_ant;                    /* what TX_ANT_CONFIGURATION said */
    const char *why;                    /* a command it could not read */

    uint8_t  rx[IWXSIM_RX_BYTES];       /* the packets not yet taken */
    size_t   rx_used;
};

/* A simulated AX201 with two antennas, both bands and LAR. */
void iwxsim_init(struct iwxsim *s, bool nvm_v4);

/* A command's bytes, as `iwx_cmd_bytes` wrote them. False if malformed. */
bool iwxsim_command(struct iwxsim *s, const uint8_t *bytes, size_t length);

/* The receive buffer's packets, ended as the chip ends them, and emptied. */
size_t iwxsim_take(struct iwxsim *s, uint8_t out[IWXSIM_RX_BYTES]);

#endif
