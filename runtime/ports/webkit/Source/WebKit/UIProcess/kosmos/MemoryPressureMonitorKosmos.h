/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **What the machine has left, watched for WebKit** (`roadmap.md`, *A daily
 * driver* 5, piece 2): Linux's `MemoryPressureMonitor`, for Kosmos. One in
 * the UI process, started with the first pool; see the .cpp.
 */

#pragma once

namespace WebKit {

void startKosmosMemoryPressureMonitor();

} // namespace WebKit
