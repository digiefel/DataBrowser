// clang -O2 energy.c -o energy -framework CoreFoundation -lIOReport
// ./energy <seconds>: prints, as JSON, the mean power in watts of the CPU, the GPU and the memory, without administrator rights.
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
typedef struct IOReportSubscription *IOReportSubscriptionRef;
CFMutableDictionaryRef IOReportCopyChannelsInGroup(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
IOReportSubscriptionRef IOReportCreateSubscription(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef, int32_t);
CFStringRef IOReportChannelGetChannelName(CFDictionaryRef);
CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef);
int main(int argc, char **argv) {
  double seconds = argc > 1 ? atof(argv[1]) : 10;
  CFMutableDictionaryRef channels = IOReportCopyChannelsInGroup(CFSTR("Energy Model"), NULL, 0, 0, 0), used = NULL;
  IOReportSubscriptionRef s = IOReportCreateSubscription(NULL, channels, &used, 0, NULL);
  if (!s) { fprintf(stderr, "no energy counters\n"); return 1; }
  CFDictionaryRef a = IOReportCreateSamples(s, used, NULL);
  CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
  usleep((useconds_t)(seconds * 1e6));
  CFDictionaryRef b = IOReportCreateSamples(s, used, NULL);
  double dt = CFAbsoluteTimeGetCurrent() - t0;
  CFArrayRef list = CFDictionaryGetValue(IOReportCreateSamplesDelta(a, b, NULL), CFSTR("IOReportChannels"));
  double cpu = 0, gpu = 0, dram = 0;
  for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
    CFDictionaryRef c = CFArrayGetValueAtIndex(list, i);
    char name[128] = "", unit[32] = "";
    CFStringGetCString(IOReportChannelGetChannelName(c), name, sizeof name, kCFStringEncodingUTF8);
    CFStringRef u = IOReportChannelGetUnitLabel(c);
    if (u) CFStringGetCString(u, unit, sizeof unit, kCFStringEncodingUTF8);
    double scale = strstr(unit, "nJ") ? 1e-9 : strstr(unit, "uJ") ? 1e-6 : 1e-3;
    double w = IOReportSimpleGetIntegerValue(c, 0) * scale / dt;
    size_t n = strlen(name);
    if (!strcmp(name, "GPU Energy")) gpu += w;
    else if (n >= 10 && !strcmp(name + n - 10, "CPU Energy")) cpu += w;
    else if (!strncmp(name, "DRAM", 4)) dram += w;
  }
  printf("{\"cpu\": %.2f, \"gpu\": %.2f, \"dram\": %.2f}\n", cpu, gpu, dram);
}
