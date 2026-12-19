// Silo: an exception recorder for crash hunting (SILO_TSSHIM_EXCEPTIONS=1), off by default.
//
// Why: Forza Horizon 6 under Wine crashes now and then with "Unhandled Exception" and an all-zero stack in its own
// CrashReport.xml, then hangs while terminating, so neither the game nor Wine says what failed. A vectored handler
// sees every exception first, before the game's own handlers and before Wine 0054's exception chain, so it can write
// down the one that matters: code, address, module + offset, the faulting registers and the unwound stack.
//
// The game's copy protection raises invalid-instruction exceptions by the thousand, and C++ exceptions are normal
// control flow for some code, so each (code, address) pair is written the first time and then only at 10, 100,
// 1000, ... occurrences, and the whole file stops at a size cap. The handler never handles anything: it always
// returns EXCEPTION_CONTINUE_SEARCH, so the game behaves exactly as without it.
//
// It runs inside exception dispatch, possibly with any lock held by the faulting thread, so it avoids the loader
// lock and the C runtime's locks: module names come from the PE export directory found through VirtualQuery, the
// line goes out with one WriteFile on a handle opened at start, and the text is formatted into a stack buffer.
// The log: C:\highball\logs\exceptions-<pid>.log, next to the shim's own (HB_TSSHIM_DEBUG) log.
#include <windows.h>
#include <stdio.h>
#include <stdarg.h>
#include "excwatch.h"

static HANDLE out = INVALID_HANDLE_VALUE;
static LONG written;                       // bytes written so far
#define MAX_BYTES (64 * 1024 * 1024)
static DWORD reentry_tls = TLS_OUT_OF_INDEXES;

// Occurrence counts per (code, address), open-addressed; a full table only means less de-duplication.
#define SLOTS 8192
static volatile LONG64 slot_key[SLOTS];
static volatile LONG slot_count[SLOTS];
static LONG dropped;                       // pairs that found no slot (counted, then logged like new ones)

static LONG bump(DWORD code, ULONG_PTR addr)
{
    LONG64 key = (LONG64)(((ULONG64)code << 48) ^ (ULONG64)addr);
    ULONG64 h = ((ULONG64)key * 0x9E3779B97F4A7C15ull) >> 51;   // 13 bits
    int i;
    if (!key) key = 1;
    for (i = 0; i < 64; i++) {
        int s = (int)((h + (ULONG64)i) & (SLOTS - 1));
        LONG64 k = slot_key[s];
        if (k == 0) k = InterlockedCompareExchange64(&slot_key[s], key, 0);
        if (k == 0 || k == key) return InterlockedIncrement(&slot_count[s]);
    }
    InterlockedIncrement(&dropped);
    return 1;
}

static int worth_writing(LONG n)
{
    if (n <= 1) return 1;
    while (n % 10 == 0) n /= 10;
    return n == 1;   // 10, 100, 1000, ...
}

static void emit(const char *s, int len)
{
    DWORD w;
    if (out == INVALID_HANDLE_VALUE || len <= 0) return;
    if (InterlockedExchangeAdd(&written, len) > MAX_BYTES) return;
    WriteFile(out, s, (DWORD)len, &w, NULL);
}

// The module an address belongs to: its base, and the name in its export directory (no loader lock taken).
static ULONG_PTR module_of(ULONG_PTR addr, char *name, size_t size)
{
    MEMORY_BASIC_INFORMATION mbi;
    const IMAGE_DOS_HEADER *dos; const IMAGE_NT_HEADERS64 *nt; const IMAGE_DATA_DIRECTORY *dir;
    ULONG_PTR base;
    name[0] = 0;
    if (!addr || !VirtualQuery((void *)addr, &mbi, sizeof mbi) || mbi.State != MEM_COMMIT) return 0;
    if (mbi.Type != MEM_IMAGE) { snprintf(name, size, "%s", "<not in an image>"); return 0; }
    base = (ULONG_PTR)mbi.AllocationBase;
    dos = (const IMAGE_DOS_HEADER *)base;
    if (dos->e_magic != IMAGE_DOS_SIGNATURE) return base;
    nt = (const IMAGE_NT_HEADERS64 *)(base + (ULONG)dos->e_lfanew);
    if (nt->Signature != IMAGE_NT_SIGNATURE || nt->OptionalHeader.Magic != IMAGE_NT_OPTIONAL_HDR64_MAGIC) return base;
    dir = &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_EXPORT];
    if (dir->VirtualAddress && dir->Size) {
        const IMAGE_EXPORT_DIRECTORY *exp = (const IMAGE_EXPORT_DIRECTORY *)(base + dir->VirtualAddress);
        if (exp->Name && exp->Name < nt->OptionalHeader.SizeOfImage) snprintf(name, size, "%s", (const char *)(base + exp->Name));
    }
    if (!name[0]) {
        // The game's exe has no export directory: tell it apart by being the process image.
        if (base == (ULONG_PTR)GetModuleHandleA(NULL)) snprintf(name, size, "%s", "<game exe>");
        else snprintf(name, size, "%s", "<image without exports>");
    }
    return base;
}

// A line being built: appends never run past the buffer (snprintf's return is the untruncated length).
typedef struct { char s[4096]; int n; } text;
static void add(text *t, const char *fmt, ...)
{
    va_list ap; int r, room = (int)sizeof t->s - 1 - t->n;
    if (room <= 0) return;
    va_start(ap, fmt); r = vsnprintf(t->s + t->n, (size_t)room + 1, fmt, ap); va_end(ap);
    if (r > 0) t->n += r < room ? r : room;
}

static void where(text *t, ULONG_PTR addr)
{
    char name[96]; ULONG_PTR base = module_of(addr, name, sizeof name);
    if (base) add(t, "%p %s+0x%llx", (void *)addr, name, (unsigned long long)(addr - base));
    else add(t, "%p %s", (void *)addr, name[0] ? name : "<unmapped>");
}

static const char *code_name(DWORD c)
{
    switch (c) {
    case EXCEPTION_ACCESS_VIOLATION: return "access violation";
    case EXCEPTION_ILLEGAL_INSTRUCTION: return "illegal instruction";
    case EXCEPTION_PRIV_INSTRUCTION: return "privileged instruction";
    case EXCEPTION_INT_DIVIDE_BY_ZERO: return "integer divide by zero";
    case EXCEPTION_STACK_OVERFLOW: return "stack overflow";
    case EXCEPTION_BREAKPOINT: return "breakpoint";
    case EXCEPTION_SINGLE_STEP: return "single step";
    case EXCEPTION_IN_PAGE_ERROR: return "in-page error";
    case 0xC0000409: return "fail fast / stack buffer overrun";
    case 0xC0000374: return "heap corruption";
    case 0xE06D7363: return "C++ exception";
    case 0x406D1388: return "thread name";
    case 0x40010006: case 0x4001000A: return "debug print";
    default: return "";
    }
}

static int readable(ULONG_PTR p)
{
    MEMORY_BASIC_INFORMATION mbi;
    if (!VirtualQuery((void *)p, &mbi, sizeof mbi) || mbi.State != MEM_COMMIT || (mbi.Protect & (PAGE_GUARD | PAGE_NOACCESS))) return 0;
    return (mbi.Protect & (PAGE_READONLY | PAGE_READWRITE | PAGE_WRITECOPY | PAGE_EXECUTE_READ | PAGE_EXECUTE_READWRITE | PAGE_EXECUTE_WRITECOPY)) != 0;
}

// The return address one frame up from a context (0 if it can't be found).
static ULONG_PTR caller_of(const CONTEXT *c)
{
    CONTEXT ctx = *c; ULONG64 image = 0, frame = 0; PVOID data = NULL;
    PRUNTIME_FUNCTION fn = RtlLookupFunctionEntry(ctx.Rip, &image, NULL);
    if (fn) RtlVirtualUnwind(UNW_FLAG_NHANDLER, image, ctx.Rip, fn, &ctx, &data, &frame, NULL);
    else if (readable(ctx.Rsp)) ctx.Rip = *(ULONG64 *)ctx.Rsp;
    else return 0;
    return (ULONG_PTR)ctx.Rip;
}

static LONG CALLBACK handler(EXCEPTION_POINTERS *ep)
{
    text t; int i;
    const EXCEPTION_RECORD *er; CONTEXT ctx; SYSTEMTIME st; LONG count;
    if (!ep || !ep->ExceptionRecord || !ep->ContextRecord) return EXCEPTION_CONTINUE_SEARCH;
    er = ep->ExceptionRecord;
    // Noise with no bearing on a crash, never written.
    if (er->ExceptionCode == 0x406D1388 || er->ExceptionCode == 0x40010006 || er->ExceptionCode == 0x4001000A)
        return EXCEPTION_CONTINUE_SEARCH;
    {
        // Raised exceptions (C++ throws, RaiseException) all start inside kernelbase's RaiseException: the caller
        // tells them apart. Skipped for the protection's #UD waves, where the extra unwind would cost the most.
        ULONG_PTR key = (ULONG_PTR)er->ExceptionAddress;
        if (er->ExceptionCode != EXCEPTION_ILLEGAL_INSTRUCTION) key ^= caller_of(ep->ContextRecord) * 31;
        count = bump(er->ExceptionCode, key);
    }
    if (!worth_writing(count)) return EXCEPTION_CONTINUE_SEARCH;
    if (reentry_tls != TLS_OUT_OF_INDEXES) {
        if (TlsGetValue(reentry_tls)) return EXCEPTION_CONTINUE_SEARCH;   // a fault inside this handler
        TlsSetValue(reentry_tls, (void *)1);
    }

    t.n = 0;
    GetLocalTime(&st);
    add(&t, "%02u:%02u:%02u.%03u tid %lu: 0x%08lx %s (seen %ld) flags 0x%lx at ",
        st.wHour, st.wMinute, st.wSecond, st.wMilliseconds, (unsigned long)GetCurrentThreadId(),
        (unsigned long)er->ExceptionCode, code_name(er->ExceptionCode), (long)count, (unsigned long)er->ExceptionFlags);
    where(&t, (ULONG_PTR)er->ExceptionAddress);
    if (er->ExceptionCode == EXCEPTION_ACCESS_VIOLATION && er->NumberParameters >= 2)
        add(&t, " (%s %p)", er->ExceptionInformation[0] == 0 ? "read" : er->ExceptionInformation[0] == 1 ? "write" : "execute",
            (void *)er->ExceptionInformation[1]);
    else if (er->NumberParameters)
        add(&t, " params %p %p %p", (void *)er->ExceptionInformation[0],
            er->NumberParameters > 1 ? (void *)er->ExceptionInformation[1] : NULL,
            er->NumberParameters > 2 ? (void *)er->ExceptionInformation[2] : NULL);
    add(&t, "\n");

    // Only the rare kinds get registers and a stack: the protection's #UD waves would drown the file.
    if (er->ExceptionCode != EXCEPTION_ILLEGAL_INSTRUCTION || count == 1) {
        const CONTEXT *c = ep->ContextRecord;
        add(&t, "    rip %llx rax %llx rbx %llx rcx %llx rdx %llx rsi %llx rdi %llx rbp %llx rsp %llx\n"
                "    r8 %llx r9 %llx r10 %llx r11 %llx r12 %llx r13 %llx r14 %llx r15 %llx\n",
            c->Rip, c->Rax, c->Rbx, c->Rcx, c->Rdx, c->Rsi, c->Rdi, c->Rbp, c->Rsp,
            c->R8, c->R9, c->R10, c->R11, c->R12, c->R13, c->R14, c->R15);
        // Unwind from the faulting context (the handler's own stack is of no interest).
        ctx = *c;
        for (i = 0; i < 24; i++) {
            ULONG64 image = 0, frame = 0; PVOID handler_data = NULL;
            PRUNTIME_FUNCTION fn;
            add(&t, "    #%02d ", i); where(&t, ctx.Rip); add(&t, "\n");
            fn = RtlLookupFunctionEntry(ctx.Rip, &image, NULL);
            if (fn) RtlVirtualUnwind(UNW_FLAG_NHANDLER, image, ctx.Rip, fn, &ctx, &handler_data, &frame, NULL);
            else {   // a leaf function (or no unwind data): the return address is on top of the stack
                if (!readable(ctx.Rsp)) break;
                ctx.Rip = *(ULONG64 *)ctx.Rsp; ctx.Rsp += 8;
            }
            if (!ctx.Rip || !readable(ctx.Rsp)) break;
        }
    }
    emit(t.s, t.n);
    if (reentry_tls != TLS_OUT_OF_INDEXES) TlsSetValue(reentry_tls, NULL);
    return EXCEPTION_CONTINUE_SEARCH;
}

void excwatch_init(void)
{
    char v[8], path[MAX_PATH], head[256]; int n; SYSTEMTIME st;
    if (GetEnvironmentVariableA("SILO_TSSHIM_EXCEPTIONS", v, sizeof v) != 1 || v[0] != '1') return;
    CreateDirectoryA("C:\\highball", NULL); CreateDirectoryA("C:\\highball\\logs", NULL);
    snprintf(path, sizeof path, "C:\\highball\\logs\\exceptions-%lu.log", (unsigned long)GetCurrentProcessId());
    out = CreateFileA(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    if (out == INVALID_HANDLE_VALUE) return;
    reentry_tls = TlsAlloc();
    GetLocalTime(&st);
    n = snprintf(head, sizeof head, "== %04u-%02u-%02u %02u:%02u:%02u exception recorder on (Silo fh6-fix, SILO_TSSHIM_EXCEPTIONS=1)\n",
                 st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond);
    emit(head, n);
    AddVectoredExceptionHandler(1, handler);
}
