/* Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE. */
/*
 * **A web or a network process, started** (`docs/w7.md` W7a): this image
 * again, by `SYS_SPAWN`, in a role of its own (`KosmosLaunch.h`), handed
 * its connection and only what its role may reach. A network process gets
 * every mount and the network, since cookies, the cache and certificates
 * are files and pages come over the network; a web process gets the mounts
 * but `/Home`, and no network - what it loads, it loads by asking the
 * network process - and the sound, since a page's film plays in it
 * (`docs/media.md` M4).
 *
 * **A private window's network process** (`docs/private.md` P1) is handed
 * what a web process is - every mount but `/Home` - and the network: it
 * keeps its cookies, cache and site data in memory, so it needs no folder,
 * and with none it cannot write one by mistake. What it did read from
 * `/Home` - the authorities the person added - it is handed in a region
 * (`certificatesRegion`).
 *
 * Nebula has no paths to images and no command lines, so there is no
 * process path to choose and nothing to parse: the identifier WebKit gave
 * the process travels in the launch page.
 */

#include "config.h"
#include "ProcessLauncher.h"

#include "IPCUtilities.h"
#include "KosmosFrameTimes.h"
#include "KosmosLaunch.h"
#include <kosmos.h>
#include "netclient.h"
#include "audioclient.h"
#include <posix_program.h>
#include <wtf/NeverDestroyed.h>
#include <wtf/RunLoop.h>
#include <wtf/StdLibExtras.h>
#include <wtf/text/CString.h>

#include <dirent.h>
#include <stdio.h>

namespace WebKit {

bool kosmosPrivate;

static bool reachable(const struct storage_mount& mount, ProcessLauncher::ProcessType type)
{
    if (type == ProcessLauncher::ProcessType::Network && !kosmosPrivate)
        return true;
    return strcmp(mount.prefix, "/Home") && strncmp(mount.prefix, "/Home/", 6);
}

/*
 * What a network process gets of `/Home` from a program held to its folders:
 * the browser's own folders, and each page of the disk a person opened. A
 * capability of its own for each, so it reaches nothing else the program does.
 */
struct Share {
    CString path;
    long cap;
};

static constexpr struct { const char* path; bool write; } networkFolders[] = {
    { "/Home/Settings/JetSki", true },
    { "/Home/Settings/Filters", true },
    { "/Home/Settings/Site Icons", true },
    { "/Home/Settings/POSIX", false },
    { "/Home/Preferences/Authorities", false },
    { "/Home/Downloads", true },
};

static Vector<Share>& shares()
{
    static NeverDestroyed<Vector<Share>> all;
    return all;
}

static long sharesEndpoint = -1;

static bool share(const char* path, bool write)
{
    for (auto& each : shares()) {
        if (!strcmp(each.path.data(), path))
            return true;
    }
    long cap = storage_narrowed(path, write);
    if (cap < 0)
        return false;
    shares().append({ CString(path), cap });
    if (sharesEndpoint < 0)
        return true;
    struct message ask { }, answer { };
    KosmosShare said { -1, { } };
    strncpy(said.path, path, sizeof said.path - 1);
    ask.cap_plus_one = static_cast<uint32_t>(cap + 1);
    ask.length = sizeof said;
    memcpy(ask.data, &said, sizeof said);
    if (kosmos_call(sharesEndpoint, &ask, &answer) < 0) {
        // It ended. The next one is started with every share.
        kosmos_cap_drop(sharesEndpoint);
        sharesEndpoint = -1;
    }
    return true;
}

void kosmosShareFile(const char* path)
{
    char folder[STORAGE_PATH_MAX];
    if (kosmosPrivate || strncasecmp(path, "/Home/", 6) || strlen(path) >= sizeof folder)
        return;
    strcpy(folder, path);
    *strrchr(folder, '/') = '\0';
    if (!strcasecmp(folder, "/Home") || !share(folder, false))
        share(path, false);
}

// Where a person adds an authority (`CurlSSLHandleKosmos.cpp`).
static constexpr const char* addedCertificates = "/Home/Settings/JetSki/Certificates";

// Every `.pem` there, one after another, in a region of their own: its
// capability, and how many bytes; or -1 when there are none.
static long certificatesRegion(uint32_t& bytes)
{
    Vector<uint8_t> list;
    if (DIR* folder = opendir(addedCertificates)) {
        while (struct dirent* entry = readdir(folder)) {
            size_t length = strlen(entry->d_name);
            if (length < 5 || strcmp(entry->d_name + length - 4, ".pem"))
                continue;
            char path[512];
            if (snprintf(path, sizeof path, "%s/%s", addedCertificates, entry->d_name) >= static_cast<int>(sizeof path))
                continue;
            if (FILE* file = fopen(path, "rb")) {
                uint8_t buffer[4096];
                size_t got;
                while ((got = fread(buffer, 1, sizeof buffer, file)) > 0)
                    list.append(std::span<const uint8_t>(buffer, got));
                fclose(file);
                list.append('\n');
            }
        }
        closedir(folder);
    }
    bytes = 0;
    if (list.isEmpty())
        return -1;
    size_t pages = (list.size() + KOSMOS_PAGE_SIZE - 1) / KOSMOS_PAGE_SIZE;
    long region = kosmos_mem_create(pages);
    long address = region >= 0 ? kosmos_mem_map(region) : -1;
    if (address < 0) {
        if (region >= 0)
            kosmos_cap_drop(region);
        return -1;
    }
    memcpy(reinterpret_cast<void*>(address), list.span().data(), list.size());
    kosmos_share_unmap(static_cast<unsigned long>(address), pages);
    bytes = static_cast<uint32_t>(list.size());
    return region;
}

void ProcessLauncher::launchProcess()
{
    auto pair = IPC::Connection::createConnectionIdentifierPair();
    if (!pair)
        return;

    bool network = m_launchOptions.processType == ProcessType::Network;
    unsigned long role = network ? kosmosNetworkProcessRole : kosmosWebProcessRole;

    bool sharing = network && !kosmosPrivate;
    if (sharing) {
        if (sharesEndpoint >= 0)
            kosmos_cap_drop(std::exchange(sharesEndpoint, -1));
        for (auto& each : networkFolders) {
            if (each.write && share(each.path, true))
                continue;
            share(each.path, false);
        }
        sharing = !shares().isEmpty();
    }
    size_t shared = sharing ? shares().size() : 0;

    size_t pages = (kosmosLaunchShares + shared * sizeof(KosmosShare) + KOSMOS_PAGE_SIZE - 1) / KOSMOS_PAGE_SIZE;
    auto page = KosmosCapability::adopt(kosmos_mem_create(pages));
    long address = page ? kosmos_mem_map(page.capability()) : -1;
    if (address < 0)
        return;
    auto& launch = *reinterpret_cast<KosmosLaunch*>(address);

    Vector<int> caps {
        static_cast<int>(pair->client.region().capability()),
        static_cast<int>(pair->client.inbox().capability() | CAP_SERVE),
        static_cast<int>(pair->client.outbox().capability() | CAP_SERVE),
        static_cast<int>(page.capability()),
    };

    struct storage_mount mounts[STORAGE_MOUNTS_MAX];
    unsigned count = std::min<unsigned>(storage_mounts(mounts, STORAGE_MOUNTS_MAX), STORAGE_MOUNTS_MAX);
    launch.magic = kosmosLaunchMagic;
    launch.processIdentifier = m_launchOptions.processIdentifier.toUInt64();
    launch.mounts = 0;
    launch.network = -1;
    launch.framesTraced = kosmosFramesTraced;
    launch.privately = kosmosPrivate;
    launch.certificates = -1;
    launch.certificatesBytes = 0;
    strncpy(launch.cwd, storage_cwd(), sizeof launch.cwd - 1);
    for (unsigned i = 0; i < count; ++i) {
        if (!reachable(mounts[i], m_launchOptions.processType))
            continue;
        launch.mount[launch.mounts] = mounts[i];
        launch.mount[launch.mounts].cap = static_cast<long>(caps.size());
        caps.append(static_cast<int>(mounts[i].cap));
        launch.mounts++;
    }
    launch.console = -1;
    if (long console = posix_console_capability(); console >= 0) {
        launch.console = static_cast<int32_t>(caps.size());
        caps.append(static_cast<int>(console));
    }
    launch.audio = -1;
    if (long audio = network ? -1 : audio_client_cap(); audio >= 0) {
        launch.audio = static_cast<int32_t>(caps.size());
        caps.append(static_cast<int>(audio));
    }
    long net = network ? net_client_cap() : -1;
    if (net >= 0) {
        launch.network = static_cast<int32_t>(caps.size());
        caps.append(static_cast<int>(net));
    }
    std::optional<KosmosCapability> certificates;
    if (network && kosmosPrivate) {
        uint32_t bytes = 0;
        if (long region = certificatesRegion(bytes); region >= 0) {
            certificates = KosmosCapability::adopt(region);
            launch.certificates = static_cast<int32_t>(caps.size());
            launch.certificatesBytes = bytes;
            caps.append(static_cast<int>(region));
        }
    }
    launch.shares = -1;
    launch.shared = static_cast<uint32_t>(shared);
    auto* share = reinterpret_cast<KosmosShare*>(address + kosmosLaunchShares);
    for (size_t i = 0; i < shared; ++i) {
        share[i].cap = static_cast<int32_t>(caps.size());
        strncpy(share[i].path, shares()[i].path.data(), sizeof share[i].path - 1);
        caps.append(static_cast<int>(shares()[i].cap));
    }
    if (sharing) {
        sharesEndpoint = kosmos_endpoint();
        if (sharesEndpoint >= 0) {
            launch.shares = static_cast<int32_t>(caps.size());
            caps.append(static_cast<int>(sharesEndpoint | CAP_SERVE));
        }
    }
    kosmos_share_unmap(static_cast<unsigned long>(address), pages);

    long child = kosmos_spawn(role, caps.span().data(), caps.size(), 0);
    if (child < 0) {
        WTFLogAlways("ProcessLauncher: the %s process could not be started (%ld)", network ? "network" : "web", child);
        return;
    }

    RunLoop::mainSingleton().dispatch([protectedThis = Ref { *this }, child, identifier = WTF::move(pair->server)] mutable {
        protectedThis->didFinishLaunchingProcess(static_cast<ProcessID>(child), WTF::move(identifier));
    });
}

void ProcessLauncher::terminateProcess()
{
    if (!m_processID)
        return;
    kosmos_kill(static_cast<unsigned long>(m_processID));
}

void ProcessLauncher::platformInvalidate()
{
    m_processID = 0;
}

} // namespace WebKit
