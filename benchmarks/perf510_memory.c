// Linux / glibc only. Run one engine and encoding per fresh process.
// gcc -O2 -Wall -Wextra perf510_memory.c -ldl -o memory
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <time.h>

// Count calls on the synchronous caller thread (driver and engine together).
extern void *__libc_malloc(size_t);
extern void *__libc_calloc(size_t, size_t);
extern void *__libc_realloc(void *, size_t);
static _Thread_local size_t calls;
void *malloc(size_t n) { ++calls; return __libc_malloc(n); }
void *calloc(size_t n, size_t s) { ++calls; return __libc_calloc(n, s); }
void *realloc(void *p, size_t n) { ++calls; return __libc_realloc(p, n); }

static int64_t micros(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return now.tv_sec * INT64_C(1000000) + now.tv_nsec / 1000;
}

int main(int argc, char **argv) {
    const char *dsn = getenv("ODBC_TEST_DSN");
    if (argc != 3 || !dsn) return 1;
    unsigned encoding = atoi(argv[2]);
    if (encoding != 1 && encoding != 2) return 2;
    void *lib = dlopen(argv[1], RTLD_NOW);
    if (!lib) return 3;
    int (*init)(void) = dlsym(lib, "odbc_init");
    unsigned (*connect_db)(const char *) = dlsym(lib, "odbc_connect");
    int (*disconnect)(unsigned) = dlsym(lib, "odbc_disconnect");
    int (*query)(unsigned, const char *, const uint8_t *, unsigned, unsigned,
                 uint8_t *, unsigned, unsigned *) =
        dlsym(lib, "odbc_exec_query_params_options");
    if (!init || !connect_db || !disconnect || !query || init()) return 4;
    unsigned id = connect_db(dsn);
    const unsigned capacity = 32u << 20;
    uint8_t *bytes = malloc(capacity);
    if (!id || !bytes) return 5;
    const char *sql =
        "SELECT TOP (65536) CAST(N'ação 🙂 1234567890' AS nvarchar(32)) AS city,"
        " CAST(0x0102030405060708 AS varbinary(16)) AS payload,"
        " CAST('2026-03-02T12:34:56.123456' AS datetime2(6)) AS stamp,"
        " CAST(N'Conexão' AS nvarchar(32)) AS label,"
        " CAST(NULL AS nvarchar(10)) AS missing"
        " FROM sys.all_objects a CROSS JOIN sys.all_objects b";
    uint64_t expected = 0;
    for (int i = -1; i < 3; ++i) {
        unsigned length = 0;
        int64_t start = micros();
        size_t before = calls;
        int rc = query(id, sql, NULL, 0, encoding, bytes, capacity, &length);
        size_t count = calls - before;
        long long elapsed = micros() - start;
        if (rc || length < 17 || length > capacity || bytes[4] != 2 ||
            bytes[8] != 5 || bytes[9] != 0 || bytes[10] != 0 || bytes[11] != 0 ||
            bytes[12] != 1 || bytes[13] != 0 || bytes[14] != encoding - 1)
            return 6;
        uint64_t checksum = 0;
        for (unsigned j = 0; j < length; ++j) checksum = checksum * 31 + bytes[j];
        if (i < 0) { expected = checksum; continue; }
        if (checksum != expected) return 7;
        struct rusage info;
        if (getrusage(RUSAGE_SELF, &info)) return 8;
        printf("%s %u %d %lld %zu %ld %u %llu\n", argv[1], encoding, i, elapsed,
               count, info.ru_maxrss, length, (unsigned long long)checksum);
    }
    free(bytes);
    return disconnect(id) != 0;
}
