#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#define _WIN32_WINNT 0x0601
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <http.h>
#include <string>
#include <vector>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <array>
#include <memory>
#include <new>
#include "common.h"
#include "dashboard.h"
#pragma comment(lib,"httpapi.lib")
#pragma comment(lib,"ws2_32.lib")
#pragma comment(lib,"advapi32.lib")

static const wchar_t* MAIN_NAME=L"college-recovery";
static const wchar_t* KEY=L"SOFTWARE\\college-recovery";
static HANDLE stopEvent=nullptr;
static SERVICE_STATUS_HANDLE statusHandle=nullptr;

static DWORD checkpoint=0;
static std::string token;
static std::vector<ULONG> allowedSources;

static bool sourceAllowed(const HTTP_REQUEST* request) {
 const auto* address=request->Address.pRemoteAddress;
 if(!address||address->sa_family!=AF_INET)return false;
 const auto source=reinterpret_cast<const sockaddr_in*>(address)->sin_addr.s_addr;
 for(auto allowed:allowedSources)if(source==allowed)return true;
 return false;
}

static std::wstring setting(const wchar_t* name){
 wchar_t b[1024]={}; DWORD n=sizeof b;
 if(RegGetValueW(HKEY_LOCAL_MACHINE,KEY,name,RRF_RT_REG_SZ,nullptr,b,&n)!=ERROR_SUCCESS)return L"";
 return b;
}
static void report(DWORD state,DWORD err=0){SERVICE_STATUS s{};s.dwServiceType=SERVICE_WIN32_OWN_PROCESS;s.dwCurrentState=state;s.dwWin32ExitCode=err;s.dwControlsAccepted=state==SERVICE_RUNNING?SERVICE_ACCEPT_STOP|SERVICE_ACCEPT_SHUTDOWN:0;s.dwWaitHint=(state==SERVICE_START_PENDING||state==SERVICE_STOP_PENDING)?30000:0;s.dwCheckPoint=s.dwWaitHint?++checkpoint:0;SetServiceStatus(statusHandle,&s);}
static DWORD WINAPI handler(DWORD c,DWORD,void*,void*){if(c==SERVICE_CONTROL_STOP||c==SERVICE_CONTROL_SHUTDOWN){if(stopEvent)SetEvent(stopEvent);}return NO_ERROR;}
static DWORD stateOf(const wchar_t* name){
 SC_HANDLE m=OpenSCManagerW(nullptr,nullptr,SC_MANAGER_CONNECT);if(!m)return 0;
 SC_HANDLE s=OpenServiceW(m,name,SERVICE_QUERY_STATUS);DWORD state=0;
 if(s){SERVICE_STATUS_PROCESS p{};DWORD n=0;if(QueryServiceStatusEx(s,SC_STATUS_PROCESS_INFO,(LPBYTE)&p,sizeof p,&n))state=p.dwCurrentState;CloseServiceHandle(s);}CloseServiceHandle(m);return state;
}
static bool authorized(const HTTP_REQUEST* r){
 const auto& h=r->Headers.KnownHeaders[HttpHeaderAuthorization];std::string expected="Bearer "+token;
 if(!h.pRawValue||h.RawValueLength!=expected.size())return false;
 volatile unsigned char d=0;for(size_t i=0;i<expected.size();++i)d=static_cast<unsigned char>(d|(static_cast<unsigned char>(h.pRawValue[i])^static_cast<unsigned char>(expected[i])));return d==0;
}
static bool headerIs(const HTTP_REQUEST* r,const char* name,const char* value){for(USHORT i=0;i<r->Headers.UnknownHeaderCount;++i){auto& h=r->Headers.pUnknownHeaders[i];if(h.NameLength==strlen(name)&&_strnicmp(h.pName,name,h.NameLength)==0&&h.RawValueLength==strlen(value)&&memcmp(h.pRawValue,value,h.RawValueLength)==0)return true;}return false;}
static void respond(HANDLE q,const HTTP_REQUEST* r,USHORT code,const char* reason,const std::string& body,const char* contentType="application/json; charset=utf-8"){
 HTTP_RESPONSE res{};res.StatusCode=code;res.pReason=reason;res.ReasonLength=(USHORT)strlen(reason);
 auto set=[&](HTTP_HEADER_ID id,const char* v){res.Headers.KnownHeaders[id].pRawValue=v;res.Headers.KnownHeaders[id].RawValueLength=(USHORT)strlen(v);};
 set(HttpHeaderContentType,contentType);set(HttpHeaderCacheControl,"no-store");
 HTTP_UNKNOWN_HEADER security[3]{};const char* hn[]={"X-Content-Type-Options","X-Frame-Options","Content-Security-Policy"};const char* hv[]={"nosniff","DENY","default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; connect-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"};for(int i=0;i<3;++i){security[i].pName=hn[i];security[i].NameLength=static_cast<USHORT>(strlen(hn[i]));security[i].pRawValue=hv[i];security[i].RawValueLength=static_cast<USHORT>(strlen(hv[i]));}res.Headers.UnknownHeaderCount=3;res.Headers.pUnknownHeaders=security;
 std::string len=std::to_string(body.size());set(HttpHeaderContentLength,len.c_str());
 HTTP_DATA_CHUNK chunk{};chunk.DataChunkType=HttpDataChunkFromMemory;chunk.FromMemory.pBuffer=(PVOID)body.data();chunk.FromMemory.BufferLength=(ULONG)body.size();res.EntityChunkCount=1;res.pEntityChunks=&chunk;
 ULONG sent=0;HttpSendHttpResponse(q,r->RequestId,HTTP_SEND_RESPONSE_FLAG_DISCONNECT,&res,nullptr,&sent,nullptr,0,nullptr,nullptr);
}
static std::string health(){
 MEMORYSTATUSEX m{};m.dwLength=sizeof m;BOOL mem=GlobalMemoryStatusEx(&m);
 wchar_t win[MAX_PATH]{};ULARGE_INTEGER freeBytes{};BOOL disk=GetWindowsDirectoryW(win,MAX_PATH)&&GetDiskFreeSpaceExW(win,&freeBytes,nullptr,nullptr);
 return "{\"uptime_seconds\":"+std::to_string(GetTickCount64()/1000)+",\"memory_percent\":"+(mem?std::to_string(m.dwMemoryLoad):"null")+",\"system_disk_free_bytes\":"+(disk?std::to_string(freeBytes.QuadPart):"null")+",\"rdp_state\":"+std::to_string(stateOf(L"TermService"))+",\"ssh_state\":"+std::to_string(stateOf(L"sshd"))+",\"anydesk_state\":"+std::to_string(stateOf(L"AnyDesk"))+",\"restart_service_state\":"+std::to_string(stateOf(cr::restartName))+",\"reboot_enabled\":"+std::string("false")+"}";
}
static void request(HANDLE q,HTTP_REQUEST* r){
 if(!r->pSslInfo||!sourceAllowed(r)){respond(q,r,403,"Forbidden","{\"error\":\"forbidden\"}");return;}
 if(r->Verb==HttpVerbGET&&r->CookedUrl.AbsPathLength==sizeof(wchar_t)&&r->CookedUrl.pAbsPath[0]==L'/'&&!r->CookedUrl.QueryStringLength){respond(q,r,200,"OK",dashboard,"text/html; charset=utf-8");return;}
 if(!authorized(r)){respond(q,r,403,"Forbidden","{\"error\":\"forbidden\"}");return;}
 if(r->Flags&HTTP_REQUEST_FLAG_MORE_ENTITY_BODY_EXISTS){respond(q,r,400,"Bad Request","{\"error\":\"no body allowed\"}");return;}
 auto cl=r->Headers.KnownHeaders[HttpHeaderContentLength];if(cl.RawValueLength&&(cl.RawValueLength!=1||cl.pRawValue[0]!='0')){respond(q,r,400,"Bad Request","{\"error\":\"no body allowed\"}");return;}
 if(r->Headers.KnownHeaders[HttpHeaderTransferEncoding].RawValueLength||r->CookedUrl.QueryStringLength){respond(q,r,400,"Bad Request","{\"error\":\"no query or body allowed\"}");return;}
 std::wstring path(r->CookedUrl.pAbsPath,r->CookedUrl.AbsPathLength/sizeof(wchar_t));
 if(r->Verb==HttpVerbGET&&path==L"/health"){respond(q,r,200,"OK",health());return;}
 if(r->Verb!=HttpVerbPOST){respond(q,r,404,"Not Found","{\"error\":\"not found\"}");return;}
 const wchar_t* service=nullptr;bool restart=false;
 if(path==L"/repair/rdp")service=L"TermService";else if(path==L"/repair/ssh")service=L"sshd";else if(path==L"/repair/anydesk")service=L"AnyDesk";
 else if(path==L"/restart/rdp"){service=L"TermService";restart=true;}else if(path==L"/restart/ssh"){service=L"sshd";restart=true;}else if(path==L"/restart/anydesk"){service=L"AnyDesk";restart=true;}
 else{respond(q,r,404,"Not Found","{\"error\":\"not found\"}");return;}
 if(restart&&!headerIs(r,"X-Recovery-Confirm","RESTART")){respond(q,r,400,"Bad Request","{\"error\":\"confirmation required\"}");return;}
 const auto result=cr::gatedRepair(service,restart);
 if(result==cr::RepairResult::blocked){respond(q,r,429,"Too Many Requests","{\"error\":\"maintenance or repair cooldown\"}");return;}
 bool ok=result==cr::RepairResult::succeeded;
 respond(q,r,ok?200:503,ok?"OK":"Service Unavailable",ok?"{\"ok\":true}":"{\"ok\":false}");
 // Response precedes logging; no dependency on the log for repair.
 cr::dispatchLog(ok?L"log-manual-ok":L"log-manual-failed");
}
// Keep the HTTP receive loop available for the service heartbeat even while
// an SCM call or a client response is pending. Each slot owns its receive buffer.
using RequestBuffer = std::vector<unsigned long long>;

struct RequestWork {
 HANDLE queue;
 RequestBuffer buffer;
};

static DWORD WINAPI handleRequest(void* data) {
 std::unique_ptr<RequestWork> work(static_cast<RequestWork*>(data));
 try {
  request(work->queue,reinterpret_cast<HTTP_REQUEST*>(work->buffer.data()));
 } catch (...) {
  const auto* incoming=reinterpret_cast<HTTP_REQUEST*>(work->buffer.data());
  HttpCancelHttpRequest(work->queue,incoming->RequestId,nullptr);
 }
 return ERROR_SUCCESS;
}

static void submit(HANDLE queue,RequestBuffer& received,std::array<HANDLE,4>& workers) {
 const auto id=reinterpret_cast<const HTTP_REQUEST*>(received.data())->RequestId;
 for(auto& slot:workers) {
  if(slot) {
   if(WaitForSingleObject(slot,0)!=WAIT_OBJECT_0)continue;
   CloseHandle(slot);
   slot=nullptr;
  }
  std::unique_ptr<RequestWork> work(new(std::nothrow) RequestWork{queue,{}});
  if(!work)break;
  RequestBuffer replacement;
  try { replacement.resize(received.size()); } catch (const std::bad_alloc&) { break; }
  work->buffer.swap(received);
  received.swap(replacement);
  auto* context=work.release();
  slot=CreateThread(nullptr,0,handleRequest,context,0,nullptr);
  if(slot)return;
  delete context;
  break;
 }
 HttpCancelHttpRequest(queue,id,nullptr);
}

static DWORD runMain(){
 auto wtoken=setting(L"Token"),prefix=setting(L"Prefix");if(wtoken.size()!=64||prefix.rfind(L"https://",0)!=0)return ERROR_INVALID_DATA;
 for(wchar_t c:wtoken){if(!((c>=L'0'&&c<=L'9')||(c>=L'a'&&c<=L'f')))return ERROR_INVALID_DATA;token.push_back((char)c);}
 auto sources=setting(L"AllowedSources");
 // Existing installations are loopback-only until an administrator supplies sources.
 if(sources.empty()&&prefix.rfind(L"https://127.0.0.1:",0)==0)sources=L"127.0.0.1";
 if(sources.empty())return ERROR_INVALID_DATA;
 for(size_t offset=0;offset<sources.size();){
  const auto end=sources.find(L',',offset);
  const auto ip=sources.substr(offset,end==std::wstring::npos?end:end-offset);
  IN_ADDR address{};
  if(InetPtonW(AF_INET,ip.c_str(),&address)!=1)return ERROR_INVALID_DATA;
  allowedSources.push_back(address.s_addr);
  if(end==std::wstring::npos)break;
  offset=end+1;
 }
 HTTPAPI_VERSION version=HTTPAPI_VERSION_2;ULONG e=HttpInitialize(version,HTTP_INITIALIZE_SERVER,nullptr);if(e)return e;
 HANDLE q=nullptr;HTTP_SERVER_SESSION_ID session=0;HTTP_URL_GROUP_ID group=0;HANDLE ping=nullptr,pong=nullptr,io=nullptr;
 e=HttpCreateServerSession(version,&session,0);if(!e)e=HttpCreateUrlGroup(session,&group,0);if(!e)e=HttpCreateRequestQueue(version,nullptr,nullptr,0,&q);
 if(!e){HTTP_BINDING_INFO bind{};bind.Flags.Present=1;bind.RequestQueueHandle=q;e=HttpSetUrlGroupProperty(group,HttpServerBindingProperty,&bind,sizeof bind);}
 if(!e)e=HttpAddUrlToUrlGroup(group,prefix.c_str(),0,0);
 if(!e){ping=cr::event(cr::mainPing);pong=cr::event(cr::mainPong);io=CreateEventW(nullptr,TRUE,FALSE,nullptr);if(!ping||!pong||!io)e=ERROR_GEN_FAILURE;}
 std::array<HANDLE,4> workers{};
 if(!e){report(SERVICE_RUNNING);RequestBuffer buffer(8192); // aligned, 64 KiB fixed buffer
  while(WaitForSingleObject(stopEvent,0)!=WAIT_OBJECT_0){if(WaitForSingleObject(ping,0)==WAIT_OBJECT_0)SetEvent(pong);ResetEvent(io);OVERLAPPED ov{};ov.hEvent=io;auto r=reinterpret_cast<HTTP_REQUEST*>(buffer.data());ZeroMemory(r,sizeof *r);ULONG bytes=0;
   ULONG rc=HttpReceiveHttpRequest(q,HTTP_NULL_ID,0,r,(ULONG)(buffer.size()*sizeof(buffer[0])),nullptr,&ov);
   if(rc==ERROR_IO_PENDING){HANDLE ev[]={stopEvent,io,ping};for(;;){DWORD wait=WaitForMultipleObjects(3,ev,FALSE,INFINITE);if(wait==WAIT_OBJECT_0+2){SetEvent(pong);continue;}if(wait==WAIT_OBJECT_0){CancelIoEx(q,&ov);GetOverlappedResult(q,&ov,&bytes,TRUE);rc=ERROR_OPERATION_ABORTED;}else if(wait==WAIT_OBJECT_0+1){rc=GetOverlappedResult(q,&ov,&bytes,FALSE)?NO_ERROR:GetLastError();}else{CancelIoEx(q,&ov);GetOverlappedResult(q,&ov,&bytes,TRUE);rc=ERROR_GEN_FAILURE;}break;}}
   if(rc==NO_ERROR){submit(q,buffer,workers);}else if(rc==ERROR_MORE_DATA){if(r->RequestId!=HTTP_NULL_ID)HttpCancelHttpRequest(q,r->RequestId,nullptr);else{e=rc;break;}}else if(rc!=ERROR_OPERATION_ABORTED&&rc!=ERROR_CONNECTION_INVALID){e=rc;break;}
  }
 }
 report(SERVICE_STOP_PENDING);
 if(q)HttpShutdownRequestQueue(q);
 for(auto slot:workers)if(slot){WaitForSingleObject(slot,INFINITE);CloseHandle(slot);}
 if(io)CloseHandle(io);if(ping)CloseHandle(ping);if(pong)CloseHandle(pong);if(group)HttpCloseUrlGroup(group);if(session)HttpCloseServerSession(session);if(q)HttpCloseRequestQueue(q);HttpTerminate(HTTP_INITIALIZE_SERVER,nullptr);return e;
}
static void WINAPI serviceMain(DWORD,LPWSTR*){statusHandle=RegisterServiceCtrlHandlerExW(MAIN_NAME,handler,nullptr);if(!statusHandle)return;report(SERVICE_START_PENDING);stopEvent=CreateEventW(nullptr,TRUE,FALSE,nullptr);if(!stopEvent){report(SERVICE_STOPPED,GetLastError());return;}DWORD e=runMain();report(SERVICE_STOPPED,e);CloseHandle(stopEvent);}
int wmain(int argc,wchar_t** argv){if(argc==2&&wcscmp(argv[1],L"--version")==0){std::puts("college-recovery 1.0.0");return 0;}if(argc!=1)return ERROR_INVALID_PARAMETER;SERVICE_TABLE_ENTRYW table[]={{const_cast<LPWSTR>(MAIN_NAME),serviceMain},{nullptr,nullptr}};return StartServiceCtrlDispatcherW(table)?0:(int)GetLastError();}
