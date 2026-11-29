/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **What the machine has left, watched for WebKit** (`roadmap.md`, *A daily
 * driver* 5, piece 2): Linux's `MemoryPressureMonitor`, for Kosmos.
 *
 * WebKit gives memory back when it is told the machine is short - the
 * back/forward cache, the cache of web processes kept warm, the memory
 * cache, JavaScript's collector run, the decoded images - and on Kosmos
 * nothing told it, so a browser left open held what it had held at its
 * busiest. Linux's port reads /proc/meminfo on a thread of its own; Nebula
 * says how many pages are free through `sysconf(_SC_AVPHYS_PAGES)`, one
 * system call, so this is a timer on the UI process's main run loop rather
 * than a thread that sleeps: nothing here waits, and the timer is already
 * where the answer is wanted.
 *
 * The thresholds are Linux's: at 90% of the machine in use the UI process
 * and every web and network process are told (`sendMemoryPressureEvent`,
 * the message Linux sends), and at 95% it is critical, which also drops
 * what a page would take a moment to build again. Each process holds off
 * at least five seconds after answering (`MemoryPressureHandlerUnix.cpp`),
 * so a machine that stays full is not told every second.
 *
 * Polled every 5 s while under half the machine is used, as Linux does,
 * and every second above it, when the answer could be needed soon.
 */

#include "config.h"
#include "MemoryPressureMonitorKosmos.h"

#include "WebProcessPool.h"

#include <unistd.h>
#include <wtf/CheckedPtr.h>
#include <wtf/MemoryPressureHandler.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/RunLoop.h>

namespace WebKit {

static constexpr long s_pressurePercentage = 90;
static constexpr long s_criticalPercentage = 95;
static constexpr long s_closerPercentage = 50;
static constexpr Seconds s_slowPoll { 5_s };
static constexpr Seconds s_fastPoll { 1_s };

class KosmosMemoryPressureMonitor : public CanMakeCheckedPtr<KosmosMemoryPressureMonitor> {
    WTF_DEPRECATED_MAKE_FAST_ALLOCATED(KosmosMemoryPressureMonitor);
    WTF_OVERRIDE_DELETE_FOR_CHECKED_PTR(KosmosMemoryPressureMonitor);
public:
    KosmosMemoryPressureMonitor()
        : m_timer(RunLoop::mainSingleton(), "KosmosMemoryPressureMonitor"_s, this, &KosmosMemoryPressureMonitor::poll)
    {
    }

    void start()
    {
        if (m_timer.isActive())
            return;
        m_timer.startOneShot(s_slowPoll);
    }

private:
    void poll()
    {
        long total = sysconf(_SC_PHYS_PAGES);
        long free = sysconf(_SC_AVPHYS_PAGES);

        if (total <= 0 || free < 0) {
            m_timer.startOneShot(s_slowPoll);
            return;
        }

        long used = 100 - free * 100 / total;

        // Said when it changes - short, critical, or no longer short - not
        // on every poll a machine stays short for.
        int state = used >= s_criticalPercentage ? 2 : used >= s_pressurePercentage ? 1 : 0;
        if (state != m_said) {
            if (state)
                WTFLogAlways("webkit: memory pressure%s, %ld%% of the machine in use, %ld MB free",
                    state == 2 ? ", critical" : "", used, free * pageSize() / (1024 * 1024));
            else
                WTFLogAlways("webkit: memory pressure over, %ld%% of the machine in use", used);
            m_said = state;
        }

        if (state) {
            bool critical = state == 2;

            MemoryPressureHandler::singleton().triggerMemoryPressureEvent(critical);
            for (auto& pool : WebProcessPool::allProcessPools())
                pool->sendMemoryPressureEvent(critical);
        }

        m_timer.startOneShot(used >= s_closerPercentage ? s_fastPoll : s_slowPoll);
    }

    static long pageSize()
    {
        long size = sysconf(_SC_PAGESIZE);
        return size > 0 ? size : 4096;
    }

    RunLoop::Timer m_timer;
    int m_said { 0 };
};

void startKosmosMemoryPressureMonitor()
{
    static NeverDestroyed<KosmosMemoryPressureMonitor> monitor;
    monitor->start();
}

} // namespace WebKit
