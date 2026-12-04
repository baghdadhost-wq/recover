#include "../src/policy.h"
#ifndef POLICY_FREESTANDING
#include <cstdio>
#include <cstdlib>
#endif
static unsigned count=0;
static unsigned failures=0;
static void check(bool ok){++count;if(!ok)++failures;}
int main(){using namespace policy;check(eligible(100,0));check(!eligible(100,101));check(!eligible(100,100));check(!eligible(100+cooldown-1,100));check(eligible(100+cooldown,100));check(eligible(100+cooldown+1,100));check(restart_window(3,0,20261204,20261204,20261203));check(!restart_window(2,59,20261204,20261204,20261203));check(!restart_window(3,1,20261204,20261204,20261203));check(!restart_window(10,0,20261204,20261204,20261203));check(!restart_window(3,0,20261204,20261204,20261204));check(!restart_window(3,0,20261204,20261203,20261203));check(!restart_window(3,0,20261204,20261204,20261205));for(unsigned hour=0;hour<24;++hour)for(unsigned minute=0;minute<60;++minute)check(restart_window(hour,minute,20261204,20261204,0)==(hour==3&&minute==0));check(!restart_window(3,0,20261204,20261204,0x100000000ULL));
check(!on_time(99,100));check(on_time(100,100));check(on_time(100+restartLatency-1,100));check(!on_time(100+restartLatency,100));
#ifndef POLICY_FREESTANDING
std::printf("%s %u policy checks (%u failures)\n",failures?"FAIL":"PASS",count,failures);
#endif
return failures||count!=1458 ? 1 : 0;
}

