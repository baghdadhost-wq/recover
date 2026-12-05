#pragma once
#include <windows.h>
#include <sddl.h>
#include <aclapi.h>
#include <string>
#include <cstdio>
#include <cwchar>
#include <cstdint>
#include "policy.h"
#pragma comment(lib,"advapi32.lib")
namespace cr {
inline constexpr wchar_t key[]=L"SOFTWARE\\college-recovery";
inline constexpr wchar_t mainName[]=L"college-recovery";
inline constexpr wchar_t restartName[]=L"college-restart";
inline constexpr wchar_t mainPing[]=L"Global\\college-recovery-ping-v1";
inline constexpr wchar_t mainPong[]=L"Global\\college-recovery-pong-v1";
inline constexpr wchar_t restartPing[]=L"Global\\college-restart-ping-v1";
inline constexpr wchar_t restartPong[]=L"Global\\college-restart-pong-v1";
struct Handle { HANDLE h; explicit Handle(HANDLE v=nullptr):h(v){} ~Handle(){if(h&&h!=INVALID_HANDLE_VALUE)CloseHandle(h);} Handle(const Handle&)=delete; Handle& operator=(const Handle&)=delete; operator HANDLE() const{return h;} };
struct Sec { PSECURITY_DESCRIPTOR sd=nullptr; SECURITY_ATTRIBUTES a{}; Sec(){if(ConvertStringSecurityDescriptorToSecurityDescriptorW(L"D:P(A;;GA;;;SY)(A;;GA;;;BA)",SDDL_REVISION_1,&sd,nullptr)){a.nLength=sizeof a;a.lpSecurityDescriptor=sd;}} ~Sec(){if(sd)LocalFree(sd);} };
inline bool trustedObject(HANDLE object) {
    PSID owner = nullptr;
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (GetSecurityInfo(object, SE_KERNEL_OBJECT, OWNER_SECURITY_INFORMATION,
        &owner, nullptr, nullptr, nullptr, &descriptor) != ERROR_SUCCESS) return false;
    const bool trusted = owner && (IsWellKnownSid(owner, WinLocalSystemSid) ||
        IsWellKnownSid(owner, WinBuiltinAdministratorsSid));
    LocalFree(descriptor);
    return trusted;
}

inline HANDLE event(const wchar_t* name, bool manual = false) {
    Sec security;
    if (!security.sd) return nullptr;
    const HANDLE handle = CreateEventW(&security.a, manual, FALSE, name);
    if (handle && !trustedObject(handle)) {
        CloseHandle(handle);
        return nullptr;
    }
    return handle;
}

inline HANDLE openEvent(const wchar_t* name, DWORD access) {
    const HANDLE handle = OpenEventW(access | READ_CONTROL, FALSE, name);
    if (handle && !trustedObject(handle)) {
        CloseHandle(handle);
        return nullptr;
    }
    return handle;
}
inline DWORD number(const wchar_t* name,DWORD fallback=0){DWORD v=0,n=sizeof v;return RegGetValueW(HKEY_LOCAL_MACHINE,key,name,RRF_RT_REG_DWORD,nullptr,&v,&n)==ERROR_SUCCESS?v:fallback;}
inline std::wstring str(const wchar_t* name){wchar_t b[1024]{};DWORD n=sizeof b;return RegGetValueW(HKEY_LOCAL_MACHINE,key,name,RRF_RT_REG_SZ,nullptr,b,&n)==ERROR_SUCCESS?b:L"";}
inline bool read64(const wchar_t* name,std::uint64_t& v){v=0;DWORD n=sizeof v;LSTATUS r=RegGetValueW(HKEY_LOCAL_MACHINE,key,name,RRF_RT_REG_QWORD,nullptr,&v,&n);return r==ERROR_SUCCESS||r==ERROR_FILE_NOT_FOUND;}
inline bool write64(const wchar_t* name,std::uint64_t v){HKEY k=nullptr;if(RegOpenKeyExW(HKEY_LOCAL_MACHINE,key,0,KEY_SET_VALUE,&k)!=ERROR_SUCCESS)return false;LSTATUS r=RegSetValueExW(k,name,0,REG_QWORD,reinterpret_cast<const BYTE*>(&v),sizeof v);if(r==ERROR_SUCCESS)r=RegFlushKey(k);RegCloseKey(k);return r==ERROR_SUCCESS;}
inline std::uint64_t now(){FILETIME f;GetSystemTimeAsFileTime(&f);return (static_cast<std::uint64_t>(f.dwHighDateTime)<<32)|f.dwLowDateTime;}
inline bool maintenance(){return number(L"Maintenance",1)!=0;} // fail closed
inline DWORD state(const wchar_t* name){SC_HANDLE m=OpenSCManagerW(nullptr,nullptr,SC_MANAGER_CONNECT);if(!m)return 0;SC_HANDLE s=OpenServiceW(m,name,SERVICE_QUERY_STATUS);SERVICE_STATUS_PROCESS p{};DWORD n=0;bool ok=s&&QueryServiceStatusEx(s,SC_STATUS_PROCESS_INFO,reinterpret_cast<BYTE*>(&p),sizeof p,&n);if(s)CloseServiceHandle(s);CloseServiceHandle(m);return ok?p.dwCurrentState:0;}
inline bool waitState(SC_HANDLE s,DWORD desired){auto end=GetTickCount64()+15000;do{SERVICE_STATUS_PROCESS p{};DWORD n=0;if(!QueryServiceStatusEx(s,SC_STATUS_PROCESS_INFO,reinterpret_cast<BYTE*>(&p),sizeof p,&n))return false;if(p.dwCurrentState==desired)return true;Sleep(500);}while(GetTickCount64()<end);return false;}
inline bool serviceStatus(SC_HANDLE service, SERVICE_STATUS_PROCESS& status) {
    DWORD size = 0;
    return QueryServiceStatusEx(service, SC_STATUS_PROCESS_INFO,
        reinterpret_cast<BYTE*>(&status), sizeof status, &size) != FALSE;
}

// Only the two product executables may be terminated, after confirming the
// SCM PID and executable path. Never terminate a third-party/shared service.
inline bool stopHungProduct(SC_HANDLE service, const wchar_t* name, DWORD pid) {
    if (!pid || (_wcsicmp(name, mainName) != 0 && _wcsicmp(name, restartName) != 0)) return false;
    Handle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_TERMINATE | SYNCHRONIZE, FALSE, pid));
    if (!process.h) return false;
    wchar_t image[32768], worker[32768];
    DWORD size = ARRAYSIZE(image);
    if (!QueryFullProcessImageNameW(process, 0, image, &size)) return false;
    const DWORD workerSize = GetModuleFileNameW(nullptr, worker, ARRAYSIZE(worker));
    if (!workerSize || workerSize == ARRAYSIZE(worker)) return false;
    std::wstring expected(worker, workerSize);
    const auto slash = expected.find_last_of(L'\\');
    if (slash == std::wstring::npos) return false;
    expected.resize(slash + 1);
    expected += name;
    expected += L".exe";
    SERVICE_STATUS_PROCESS status{};
    if (_wcsicmp(expected.c_str(), image) != 0 || !serviceStatus(service, status) ||
        status.dwProcessId != pid || status.dwServiceType != SERVICE_WIN32_OWN_PROCESS) return false;
    return TerminateProcess(process, ERROR_SERVICE_REQUEST_TIMEOUT) &&
        WaitForSingleObject(process, 10000) == WAIT_OBJECT_0 && waitState(service, SERVICE_STOPPED);
}

inline bool serviceRepair(const wchar_t* name, bool restart) {
    SC_HANDLE manager = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
    if (!manager) return false;
    SC_HANDLE service = OpenServiceW(manager, name, SERVICE_QUERY_STATUS | SERVICE_START |
        (restart ? SERVICE_STOP : 0));
    bool ok = false;
    if (service) {
        SERVICE_STATUS_PROCESS status{};
        if (serviceStatus(service, status)) {
            bool stopped = status.dwCurrentState == SERVICE_STOPPED;
            if (status.dwCurrentState == SERVICE_RUNNING && restart) {
                const bool product = _wcsicmp(name, mainName) == 0 ||
                    _wcsicmp(name, restartName) == 0;
                // The product guard already timed out its heartbeat. A stop
                // control to a suspended service can block beyond the task limit.
                if (product) {
                    stopped = stopHungProduct(service, name, status.dwProcessId);
                } else {
                    SERVICE_STATUS response{};
                    stopped = ControlService(service, SERVICE_CONTROL_STOP, &response) &&
                        waitState(service, SERVICE_STOPPED);
                }
            }
            if (stopped && !maintenance()) {
                ok = (StartServiceW(service, 0, nullptr) ||
                    GetLastError() == ERROR_SERVICE_ALREADY_RUNNING) && waitState(service, SERVICE_RUNNING);
            } else if (status.dwCurrentState == SERVICE_RUNNING && !restart) {
                ok = true;
            }
        }
        CloseServiceHandle(service);
    }
    CloseServiceHandle(manager);
    return ok;
}
enum class RepairResult { blocked, succeeded, failed };

// Keep the component lock throughout the SCM operation. Registry status is
// flushed before any SCM mutation, so a crash cannot reset the cooldown.
inline RepairResult gatedRepair(const wchar_t* name, bool restart) {
    std::wstring canonical(name);
    for (auto& ch : canonical) {
        if (ch >= L'A' && ch <= L'Z') ch += L'a' - L'A';
    }
    const std::wstring mutex = L"Global\\college-repair-" + canonical;
    Sec sec;
    if (!sec.sd) return RepairResult::blocked;
    Handle lock(CreateMutexW(&sec.a, FALSE, mutex.c_str()));
    if (!lock.h || !trustedObject(lock)) return RepairResult::blocked;
    DWORD wait = WaitForSingleObject(lock, 0);
    if (wait != WAIT_OBJECT_0 && wait != WAIT_ABANDONED) return RepairResult::blocked;
    struct Unlock {
        HANDLE mutex;
        ~Unlock() { ReleaseMutex(mutex); }
    } unlock{lock};

    if (maintenance()) return RepairResult::blocked;
    const DWORD current = state(name);
    if (current == SERVICE_RUNNING && !restart) return RepairResult::succeeded;
    if (current != SERVICE_RUNNING && current != SERVICE_STOPPED) return RepairResult::failed;
    const std::wstring field = L"LastRepair-" + canonical;
    std::uint64_t last = 0;
    const auto t = now();
    if (!read64(field.c_str(), last) || !policy::eligible(t, last) ||
        !write64(field.c_str(), t) || maintenance()) return RepairResult::blocked;
    return serviceRepair(name, restart) ? RepairResult::succeeded : RepairResult::failed;
}
// Best-effort log after action; independent files. No log failure can prevent a repair.
inline void log(const wchar_t* component,const wchar_t* message){std::wstring dir=str(L"LogDir");if(dir.empty())return;std::wstring file=dir+L"\\"+component+L".log";WIN32_FILE_ATTRIBUTE_DATA a{};if(GetFileAttributesExW(file.c_str(),GetFileExInfoStandard,&a)&&(a.nFileSizeHigh||a.nFileSizeLow>=1048576)){MoveFileExW(file.c_str(),(file+L".old").c_str(),MOVEFILE_REPLACE_EXISTING);}Handle h(CreateFileW(file.c_str(),FILE_APPEND_DATA,FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE,nullptr,OPEN_ALWAYS,FILE_ATTRIBUTE_NORMAL,nullptr));if(h.h==INVALID_HANDLE_VALUE)return;SYSTEMTIME t;GetLocalTime(&t);wchar_t line[1024]{};int n=swprintf_s(line,L"%04u-%02u-%02u %02u:%02u:%02u %ls\r\n",t.wYear,t.wMonth,t.wDay,t.wHour,t.wMinute,t.wSecond,message);if(n<=0)return;char utf[4096]{};int len=WideCharToMultiByte(CP_UTF8,0,line,n,utf,sizeof utf,nullptr,nullptr);DWORD written=0;if(len>0)WriteFile(h,utf,len,&written,nullptr);}
// Services dispatch log writes into a separate short-lived process. No wait for log I/O.
inline void dispatchLog(const wchar_t* action){wchar_t path[32768]{};DWORD n=GetModuleFileNameW(nullptr,path,32768);if(!n||n>=32768)return;std::wstring exe(path,n);auto pos=exe.find_last_of(L"\\");if(pos==std::wstring::npos)return;exe.resize(pos+1);exe+=L"college-worker.exe";std::wstring cmd=L"\""+exe+L"\" "+action;STARTUPINFOW si{};si.cb=sizeof si;PROCESS_INFORMATION pi{};if(CreateProcessW(exe.c_str(),cmd.data(),nullptr,nullptr,FALSE,CREATE_NO_WINDOW,nullptr,nullptr,&si,&pi)){CloseHandle(pi.hThread);CloseHandle(pi.hProcess);}}

}

