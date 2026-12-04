#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#define _WIN32_WINNT 0x0601
#include "common.h"

static SERVICE_STATUS_HANDLE statusHandle = nullptr;
static HANDLE stopEvent = nullptr;
static HANDLE rescheduleEvent = nullptr;

static void report(DWORD state, DWORD error = 0) {
    SERVICE_STATUS status{};
    status.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
    status.dwCurrentState = state;
    status.dwWin32ExitCode = error;
    if (state == SERVICE_RUNNING) {
        status.dwControlsAccepted = SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN |
            SERVICE_ACCEPT_TIMECHANGE | SERVICE_ACCEPT_POWEREVENT;
    }
    if (state == SERVICE_START_PENDING) status.dwWaitHint = 30000;
    SetServiceStatus(statusHandle, &status);
}

static DWORD WINAPI control(DWORD code, DWORD type, void*, void*) {
    if (code == SERVICE_CONTROL_STOP || code == SERVICE_CONTROL_SHUTDOWN) SetEvent(stopEvent);
    if (code == SERVICE_CONTROL_TIMECHANGE ||
        (code == SERVICE_CONTROL_POWEREVENT && type == PBT_APMRESUMEAUTOMATIC)) {
        SetEvent(rescheduleEvent);
    }
    return NO_ERROR;
}

static unsigned day(const SYSTEMTIME& time) {
    return time.wYear * 10000u + time.wMonth * 100u + time.wDay;
}

static bool target(SYSTEMTIME& local, FILETIME& utc) {
    GetLocalTime(&local);
    const bool afterCutoff = local.wHour >= 3;
    local.wHour = 3;
    local.wMinute = local.wSecond = local.wMilliseconds = 0;
    if (afterCutoff) {
        FILETIME date{};
        if (!SystemTimeToFileTime(&local, &date)) return false;
        ULARGE_INTEGER next{};
        next.LowPart = date.dwLowDateTime;
        next.HighPart = date.dwHighDateTime;
        next.QuadPart += 864000000000ULL;
        date.dwLowDateTime = next.LowPart;
        date.dwHighDateTime = next.HighPart;
        if (!FileTimeToSystemTime(&date, &local)) return false;
    }
    SYSTEMTIME converted{};
    return TzSpecificLocalTimeToSystemTime(nullptr, &local, &converted) &&
        SystemTimeToFileTime(&converted, &utc);
}

static bool requestRestart() {
    cr::Handle token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token.h)) return false;
    TOKEN_PRIVILEGES privileges{};
    privileges.PrivilegeCount = 1;
    privileges.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    if (!LookupPrivilegeValueW(nullptr, SE_SHUTDOWN_NAME, &privileges.Privileges[0].Luid)) return false;
    SetLastError(ERROR_SUCCESS);
    if (!AdjustTokenPrivileges(token, FALSE, &privileges, 0, nullptr, nullptr) ||
        GetLastError() != ERROR_SUCCESS) return false;
    wchar_t message[] = L"College scheduled 03:00 restart";
    return InitiateSystemShutdownExW(nullptr, message, 0, FALSE, TRUE,
        SHTDN_REASON_MAJOR_APPLICATION | SHTDN_REASON_MINOR_MAINTENANCE |
        SHTDN_REASON_FLAG_PLANNED) != FALSE;
}

static bool restartEnabled() {
    return !cr::maintenance() && cr::number(L"DailyRestartEnabled") == 1;
}

static DWORD run() {
    cr::Handle ping(cr::event(cr::restartPing)), pong(cr::event(cr::restartPong));
    cr::Handle timer(CreateWaitableTimerW(nullptr, FALSE, nullptr));
    if (!ping.h || !pong.h || !timer.h) return ERROR_GEN_FAILURE;
    report(SERVICE_RUNNING);

    for (;;) {
        SYSTEMTIME planned{};
        FILETIME when{};
        if (!target(planned, when)) return ERROR_INVALID_TIME;
        LARGE_INTEGER due{};
        due.LowPart = when.dwLowDateTime;
        due.HighPart = static_cast<LONG>(when.dwHighDateTime);
        ULONGLONG awakeAtArm = 0;
        const ULONGLONG tickAtArm = GetTickCount64();
        if (!QueryUnbiasedInterruptTime(&awakeAtArm)) return GetLastError();
        if (!SetWaitableTimer(timer, &due, 0, nullptr, nullptr, FALSE)) return GetLastError();
        HANDLE events[] = {stopEvent, rescheduleEvent, timer, ping};
        DWORD signal;
        do {
            signal = WaitForMultipleObjects(ARRAYSIZE(events), events, FALSE, INFINITE);
            if (signal == WAIT_OBJECT_0 + 3) SetEvent(pong);
        } while (signal == WAIT_OBJECT_0 + 3);
        if (signal == WAIT_OBJECT_0) return ERROR_SUCCESS;
        if (signal == WAIT_OBJECT_0 + 1) continue;
        if (signal != WAIT_OBJECT_0 + 2) return ERROR_GEN_FAILURE;

        // The absolute timer can signal on wake before SCM delivers the resume control.
        ULONGLONG awakeNow = 0;
        if (!QueryUnbiasedInterruptTime(&awakeNow)) continue;
        const auto elapsed = GetTickCount64() - tickAtArm;
        if (elapsed > (awakeNow - awakeAtArm) / 10000ULL + 250) continue;

        SYSTEMTIME current{};
        GetLocalTime(&current);
        std::uint64_t last = 0;
        if (!policy::on_time(cr::now(), due.QuadPart) ||
            !restartEnabled() || !cr::read64(L"LastRestartDay", last) ||
            !policy::restart_window(current.wHour, current.wMinute, day(current), day(planned), last) ||
            !cr::write64(L"LastRestartDay", day(current))) continue;

        GetLocalTime(&current);
        const bool accepted = WaitForSingleObject(stopEvent, 0) == WAIT_TIMEOUT &&
            WaitForSingleObject(rescheduleEvent, 0) == WAIT_TIMEOUT && restartEnabled() &&
            policy::restart_window(current.wHour, current.wMinute, day(current), day(planned), last) &&
            policy::on_time(cr::now(), due.QuadPart) && requestRestart();
        cr::dispatchLog(accepted ? L"log-restart-ok" : L"log-restart-failed");
    }
}

static void WINAPI serviceMain(DWORD, LPWSTR*) {
    cr::Handle stop(CreateEventW(nullptr, TRUE, FALSE, nullptr));
    cr::Handle reschedule(CreateEventW(nullptr, FALSE, FALSE, nullptr));
    stopEvent = stop;
    rescheduleEvent = reschedule;
    statusHandle = RegisterServiceCtrlHandlerExW(cr::restartName, control, nullptr);
    if (!statusHandle) return;
    report(SERVICE_START_PENDING);
    report(SERVICE_STOPPED, stop.h && reschedule.h ? run() : ERROR_GEN_FAILURE);
}

int wmain(int argc, wchar_t** argv) {
    if (argc == 2 && wcscmp(argv[1], L"--version") == 0) {
        puts("college-restart 1.0.0");
        return 0;
    }
    if (argc != 1) return ERROR_INVALID_PARAMETER;
    SERVICE_TABLE_ENTRYW table[] = {{const_cast<LPWSTR>(cr::restartName), serviceMain}, {nullptr, nullptr}};
    return StartServiceCtrlDispatcherW(table) ? 0 : static_cast<int>(GetLastError());
}
