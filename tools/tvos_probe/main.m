// tvOS memory probe (docs/apple-port-plan.md, phase 0): does the guest memory layout the runtime needs
// work on a real Apple TV? Shows each result on screen, so nothing but the TV is needed to read it.
//
// Address space: the limits tvOS gives this process (TASK_VM_INFO), whether Extended Virtual Addressing is
// in effect, the largest single reservation, and the largest free holes.
//
// A. Contiguous layout, the exact sequence of sdk/runtime/kernel/memory.cpp (Apple branch):
//   1. reserve 4 GB PROT_NONE (hints 0x200000000, 0x300000000, then anywhere)
//   2. map 64 MB shared anonymous memory at +0x80000000 (MAP_FIXED)
//   3. vm_remap the same pages at +0xF0000000 (the write-combined view)
//   4. write through one view, read through the other
//   5. commit (mprotect RW) and touch 128 MB of ordinary guest pages
//
// B. Sparse layout, tried when A fails: only the pieces of the 4 GB guest space the game touches - a low
//    region (XBE image and heaps) and the two 64 MB physical windows - at the same offsets from one base,
//    the gaps between them left to the system. Then steps 2 to 5 on that base.
#import <UIKit/UIKit.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <sys/mman.h>
#include <unistd.h>

static const uint64_t kSpace = 1ull << 32;
static const uint64_t kContiguousBase = 0x80000000ull;
static const uint64_t kWriteCombineBase = 0xF0000000ull;
static const uint64_t kPhysicalSize = 64ull << 20;
static const uint64_t kCommitTest = 128ull << 20;  // at guest 0x00010000, where an XBE image loads
static const uint64_t kMB = 1ull << 20;

static void Line(NSMutableString* out, NSString* fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static void Line(NSMutableString* out, NSString* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString* s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    [out appendFormat:@"%@\n", s];
    NSLog(@"probe: %@", s);
}

// TASK_VM_INFO's address range, the largest single PROT_NONE reservation, and the largest free holes
static void AddressSpace(NSMutableString* out) {
    task_vm_info_data_t vi = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vi, &count) == KERN_SUCCESS)
        Line(out, @"address space %#llx-%#llx (%.1f GB): extended virtual addressing %@", vi.min_address, vi.max_address,
             (vi.max_address - vi.min_address) / 1073741824.0, vi.max_address > 0x400000000ull ? @"ON" : @"off");

    uint64_t lo = 0, hi = 16ull << 30;  // largest reservation, to 64 MB
    while (hi - lo > 64 * kMB) {
        uint64_t mid = (lo + hi) / 2 & ~(64 * kMB - 1);
        void* p = mmap(NULL, mid, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (p == MAP_FAILED) hi = mid;
        else { munmap(p, mid); lo = mid; }
    }
    Line(out, @"largest single reservation: %llu MB", lo / kMB);

    // free holes between mapped regions, the four largest
    uint64_t holes[4][2] = {{0}};
    vm_address_t addr = 0, prev_end = vi.min_address;
    for (;;) {
        vm_size_t size = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t n = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        bool done = vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &n, &obj) != KERN_SUCCESS;
        uint64_t start = done ? vi.max_address : addr;
        if (start > prev_end) {
            uint64_t len = start - prev_end;
            for (int i = 0; i < 4; i++)
                if (len > holes[i][1]) {
                    memmove(holes[i + 1], holes[i], sizeof(holes[0]) * (3 - i));
                    holes[i][0] = prev_end; holes[i][1] = len;
                    break;
                }
        }
        if (done) break;
        prev_end = addr + size;
        addr += size;
    }
    for (int i = 0; i < 4 && holes[i][1]; i++)
        Line(out, @"  free hole %#llx, %llu MB", holes[i][0], holes[i][1] / kMB);
}

// steps 2 to 5 on a base whose physical windows are reserved (or free): false with the failed step logged
static bool Windows(NSMutableString* out, uint8_t* b) {
    void* phys = mmap(b + kContiguousBase, kPhysicalSize, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    if (phys != b + kContiguousBase) {
        Line(out, @"[2] 64 MB shared map at +0x80000000: FAILED (%s)", strerror(errno));
        return false;
    }
    Line(out, @"[2] 64 MB shared map at +0x80000000: ok");
    vm_address_t wc = (vm_address_t)(b + kWriteCombineBase);
    vm_prot_t cur = 0, max = 0;
    kern_return_t kr = vm_remap(mach_task_self(), &wc, kPhysicalSize, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, mach_task_self(),
                                (vm_address_t)(b + kContiguousBase), FALSE, &cur, &max, VM_INHERIT_NONE);
    if (kr != KERN_SUCCESS || wc != (vm_address_t)(b + kWriteCombineBase)) {
        Line(out, @"[3] vm_remap at +0xF0000000: FAILED (kr %d: %s)", kr, mach_error_string(kr));
        return false;
    }
    Line(out, @"[3] vm_remap at +0xF0000000: ok");

    volatile uint32_t* c = (volatile uint32_t*)(b + kContiguousBase);
    volatile uint32_t* w = (volatile uint32_t*)(b + kWriteCombineBase);
    const size_t last = kPhysicalSize / 4 - 1;
    c[0] = 0xC0FFEE01; c[last] = 0xC0FFEE02;
    w[1] = 0xBEEF0001; w[last - 1] = 0xBEEF0002;
    if (!(w[0] == 0xC0FFEE01 && w[last] == 0xC0FFEE02 && c[1] == 0xBEEF0001 && c[last - 1] == 0xBEEF0002)) {
        Line(out, @"[4] write one view, read the other: FAILED (views are not the same memory)");
        return false;
    }
    Line(out, @"[4] write one view, read the other: ok");

    uint8_t* g = b + 0x10000;
    bool commit = mprotect(g, kCommitTest, PROT_READ | PROT_WRITE) == 0;
    if (commit) {
        for (uint64_t o = 0; o < kCommitTest; o += getpagesize()) g[o] = (uint8_t)(o >> 14);
        for (uint64_t o = 0; o < kCommitTest && commit; o += getpagesize()) commit = g[o] == (uint8_t)(o >> 14);
    }
    Line(out, @"[5] commit and touch 128 MB of guest pages: %@", commit ? @"ok" : [NSString stringWithFormat:@"FAILED (%s)", strerror(errno)]);
    return commit;
}

// reserve [addr, addr+size) exactly, failing if any of it is taken (no overwrite)
static bool ReserveExact(uint64_t addr, uint64_t size) {
    vm_address_t a = (vm_address_t)addr;
    if (vm_allocate(mach_task_self(), &a, size, VM_FLAGS_FIXED) != KERN_SUCCESS) return false;
    mprotect((void*)a, size, PROT_NONE);
    return true;
}

// B: a base where the low region and both windows are free, the low region as large as possible
static uint8_t* SparseBase(NSMutableString* out, uint64_t* low_out) {
    task_vm_info_data_t vi = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vi, &count);
    const uint64_t lows[] = {1024 * kMB, 512 * kMB, 256 * kMB, 128 * kMB};
    for (int l = 0; l < 4; l++) {
        uint64_t low = lows[l];
        for (uint64_t b = (vi.min_address + 0xFFFFFFFull) & ~0xFFFFFFFull; b + kSpace <= vi.max_address; b += 64 * kMB) {
            if (!ReserveExact(b, low)) continue;
            if (!ReserveExact(b + kContiguousBase, kPhysicalSize)) { vm_deallocate(mach_task_self(), b, low); continue; }
            if (!ReserveExact(b + kWriteCombineBase, kPhysicalSize)) {
                vm_deallocate(mach_task_self(), b, low);
                vm_deallocate(mach_task_self(), b + kContiguousBase, kPhysicalSize);
                continue;
            }
            *low_out = low;
            return (uint8_t*)b;
        }
    }
    return NULL;
}

static NSString* RunProbe(void) {
    NSMutableString* out = [NSMutableString string];
    NSProcessInfo* info = [NSProcessInfo processInfo];
    Line(out, @"tvOS %@, %.1f GB RAM, host page %d KB, available to app %.0f MB", info.operatingSystemVersionString,
         info.physicalMemory / 1073741824.0, getpagesize() / 1024, os_proc_available_memory() / 1048576.0);
    AddressSpace(out);

    Line(out, @"A. contiguous 4 GB guest space (what the runtime does now)");
    uint8_t* base = NULL;
    const uint64_t hints[] = {0x200000000ull, 0x300000000ull, 0};
    for (int i = 0; i < 3 && !base; i++) {
        void* p = mmap((void*)hints[i], kSpace, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (p == MAP_FAILED) {
            Line(out, @"[1] reserve 4 GB at hint %#llx: FAILED (%s)", hints[i], strerror(errno));
            continue;
        }
        Line(out, @"[1] reserve 4 GB at hint %#llx: ok at %p", hints[i], p);
        if (Windows(out, p)) base = p;
        else munmap(p, kSpace);
    }
    if (base) {
        Line(out, @"RESULT: GO - the runtime's memory layout works as it is");
        return out;
    }

    Line(out, @"B. sparse guest space (low region + the two 64 MB windows)");
    uint64_t low = 0;
    uint8_t* sparse = SparseBase(out, &low);
    if (!sparse) {
        Line(out, @"[1] no base with the low region and both windows free: FAILED");
        Line(out, @"RESULT: NO-GO - needs Extended Virtual Addressing");
        return out;
    }
    Line(out, @"[1] base %p, low region %llu MB, windows at +0x80000000 and +0xF0000000: ok", sparse, low / kMB);
    bool ok = Windows(out, sparse);
    Line(out, @"available to app after the test: %.0f MB", os_proc_available_memory() / 1048576.0);
    if (ok) Line(out, @"RESULT: GO with the sparse layout (low region up to %llu MB)", low / kMB);
    else Line(out, @"RESULT: NO-GO - see the failed step above");
    return out;
}

@interface ProbeController : UIViewController
@end

@implementation ProbeController
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;
    UILabel* label = [[UILabel alloc] initWithFrame:CGRectInset(self.view.bounds, 90, 50)];
    label.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    label.numberOfLines = 0;
    label.adjustsFontSizeToFitWidth = YES;
    label.minimumScaleFactor = 0.5;
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont monospacedSystemFontOfSize:24 weight:UIFontWeightRegular];
    label.text = [@"Fuzion Frenzy tvOS memory probe (2)\n\n" stringByAppendingString:RunProbe()];
    [self.view addSubview:label];
}
@end

@interface ProbeApp : UIResponder <UIApplicationDelegate>
@property(strong, nonatomic) UIWindow* window;
@end

@implementation ProbeApp
- (BOOL)application:(UIApplication*)app didFinishLaunchingWithOptions:(NSDictionary*)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [ProbeController new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char* argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([ProbeApp class]));
    }
}
