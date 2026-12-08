/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * The firmware's answers to the init sequence. Every command is answered
 * at its queue slot with its own group and code, as `iwx_cmd_done` expects;
 * NVM access complete is followed by INIT_COMPLETE_NOTIF; NVM_GET_INFO and
 * MCC_UPDATE carry the payloads `iwx_nvm_get` and
 * `iwx_send_update_mcc_cmd` read.
 */

#include <string.h>

#include "iwx_ctl.h"
#include "iwxsim.h"

#define FRAME_ALIGN    0x40u
#define UNSOLICITED    0x80u            /* a queue id with its top bit set */
#define CHANNELS_V1    51u

static void put16(uint8_t *p, uint16_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }

static void put32(uint8_t *p, uint32_t v)
{
    put16(p, (uint16_t)v);
    put16(p + 2, (uint16_t)(v >> 16));
}

static uint32_t le32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

void iwxsim_init(struct iwxsim *s, bool nvm_v4)
{
    memset(s, 0, sizeof(*s));
    s->nvm_v4 = nvm_v4;
    s->lar = true;
    s->tx_chains = 0x3;
    s->mcc = (uint16_t)('U' << 8 | 'S');
    s->strap[0] = 0x024b4f53u;          /* 02:4b:4f:53:4d:53, "KOSMS" */
    s->strap[1] = 0x00004d53u;
}

/* One packet into the receive buffer: a length word, the header, the
 * payload, the next one 64 bytes on. */
static void packet(struct iwxsim *s, uint8_t group, uint8_t code, uint8_t idx, uint8_t qid,
                   const uint8_t *payload, uint32_t length)
{
    size_t room = (4u + 4u + length + FRAME_ALIGN - 1u) & ~(size_t)(FRAME_ALIGN - 1u);
    uint8_t *p = s->rx + s->rx_used;

    if (s->rx_used + room + 4u > sizeof(s->rx)) {
        s->why = "the receive buffer is full";
        return;
    }
    memset(p, 0, room);
    put32(p, 4u + length);
    p[4] = code;
    p[5] = group;
    p[6] = idx;
    p[7] = qid;
    if (length) memcpy(p + 8, payload, length);
    s->rx_used += room;
}

/* NVM_GET_INFO's answer: both bands, 11n, 11ac and 11ax, the chains, LAR,
 * and every 2.4 GHz channel but 14 and the 5 GHz ones to 173 valid. */
static uint32_t nvm_answer(const struct iwxsim *s, uint8_t *out)
{
    uint32_t length = s->nvm_v4 ? 468u : 128u;
    unsigned i;

    memset(out, 0, length);
    put16(out + 4, 0x0a1d);
    out[7] = 1;
    put32(out + 8, 0x1f);
    put32(out + 12, s->tx_chains);
    put32(out + 16, s->tx_chains);
    put32(out + 20, s->lar ? 1u : 0u);
    if (s->nvm_v4) put32(out + 24, 110);

    for (i = 0; i < CHANNELS_V1; i++) {
        uint32_t valid = (i != 13 && i < 49) ? 1u : 0u;

        if (s->nvm_v4) put32(out + 28 + 4 * i, valid);
        else put16(out + 24 + 2 * i, (uint16_t)valid);
    }
    return length;
}

bool iwxsim_command(struct iwxsim *s, const uint8_t *b, size_t length)
{
    uint8_t answer[468];
    uint32_t answer_length = 0;
    uint8_t code, group, idx, qid;
    uint16_t paylen;

    if (length < IWX_CMD_HEADER) {
        s->why = "a command shorter than its header";
        return false;
    }
    code = b[0];
    group = b[1];
    idx = b[2];
    qid = b[3];
    paylen = (uint16_t)(b[4] | b[5] << 8);

    if (group == 0) {
        s->why = "a command in group 0, which API 50 refuses";
        return false;
    }
    if ((size_t)IWX_CMD_HEADER + paylen != length) {
        s->why = "a command whose length is not its header's";
        return false;
    }

    s->commands++;
    s->last_group = group;
    s->last_code = code;

    if (group == IWX_SYSTEM_GROUP && code == IWX_SOC_CONFIGURATION_CMD && paylen >= 4) {
        s->soc_flags = (uint8_t)le32(b + IWX_CMD_HEADER);
    }
    if (group == IWX_LONG_GROUP && code == IWX_TX_ANT_CONFIGURATION_CMD && paylen >= 4) {
        s->tx_ant = le32(b + IWX_CMD_HEADER);
    }
    if (group == IWX_NVM_GROUP && code == IWX_NVM_GET_INFO) {
        answer_length = nvm_answer(s, answer);
    }
    if (group == IWX_LONG_GROUP && code == IWX_MCC_UPDATE_CMD) {
        memset(answer, 0, 24);
        put16(answer + 4, s->mcc);
        answer_length = 24;
    }

    packet(s, (uint8_t)(group | (s->refuse_code && code == s->refuse_code ? IWX_CMD_FAILED : 0)), code, idx, qid,
           answer, answer_length);

    if (group == IWX_NVM_GROUP && code == IWX_NVM_ACCESS_COMPLETE) {
        packet(s, 0, IWX_INIT_COMPLETE_NOTIF, 0, UNSOLICITED, NULL, 0);
    }
    return true;
}

size_t iwxsim_take(struct iwxsim *s, uint8_t out[IWXSIM_RX_BYTES])
{
    size_t used = s->rx_used;

    memcpy(out, s->rx, used);
    memset(out + used, 0, IWXSIM_RX_BYTES - used);
    s->rx_used = 0;
    return used;
}
