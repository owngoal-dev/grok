#include <dlfcn.h>
#include <errno.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

#ifndef OG_PROGRAM
#error OG_PROGRAM must name the packaged executable
#endif
#ifndef OG_STATIC_PREFIX
#define OG_STATIC_PREFIX ""
#endif

typedef const char *(*libroot_prefix_function)(void);

static int join_path(char output[PATH_MAX], const char *prefix, const char *suffix) {
    int length = snprintf(output, PATH_MAX, "%s%s", prefix, suffix);
    return length > 0 && length < PATH_MAX;
}

static const char *bootstrap_prefix_from_executable(char resolved[PATH_MAX]) {
    char raw_path[PATH_MAX];
    uint32_t size = sizeof(raw_path);
    if (_NSGetExecutablePath(raw_path, &size) != 0) return NULL;
    char canonical[PATH_MAX];
    if (!realpath(raw_path, canonical)) return NULL;

    static const char suffix[] = "/usr/bin/" OG_PROGRAM;
    size_t path_len = strlen(canonical);
    size_t suffix_len = sizeof(suffix) - 1;
    if (path_len < suffix_len) return NULL;
    if (strcmp(canonical + path_len - suffix_len, suffix) != 0) return NULL;

    size_t prefix_len = path_len - suffix_len;
    while (prefix_len > 1 && canonical[prefix_len - 1] == '/') prefix_len--;
    if (prefix_len >= PATH_MAX) return NULL;
    memcpy(resolved, canonical, prefix_len);
    resolved[prefix_len] = 0;
    return resolved;
}

static const char *bootstrap_prefix(void) {
    static char resolved[PATH_MAX];
    const char *configured = OG_STATIC_PREFIX;
    if (configured[0]) return configured;

    void *handle = dlopen("@executable_path/../lib/libroot.dylib", RTLD_NOW | RTLD_LOCAL);
    if (handle) {
        libroot_prefix_function get_prefix = (libroot_prefix_function)dlsym(handle, "libroot_get_jbroot_prefix");
        if (get_prefix) {
            const char *prefix = get_prefix();
            if (prefix && prefix[0] == '/') {
                size_t length = strlen(prefix);
                while (length > 1 && prefix[length - 1] == '/') length--;
                if (length < sizeof(resolved)) {
                    memcpy(resolved, prefix, length);
                    resolved[length] = 0;
                    return resolved;
                }
            }
        }
    }

    return bootstrap_prefix_from_executable(resolved);
}

static void configure_environment(const char *prefix) {
    const char *current = getenv("PATH");
    char *path = NULL;
    if (asprintf(&path, "%s/usr/local/bin:%s/usr/bin:%s/bin:%s/usr/sbin:%s/sbin%s%s",
                 prefix, prefix, prefix, prefix, prefix,
                 current && current[0] ? ":" : "", current && current[0] ? current : "") >= 0) {
        setenv("PATH", path, 1);
        free(path);
    }

    char candidate[PATH_MAX];
    const char *shell = getenv("SHELL");
    if (shell && (strncmp(shell, "/bin/", 5) == 0 || strncmp(shell, "/usr/bin/", 9) == 0) &&
        join_path(candidate, prefix, shell) && access(candidate, X_OK) == 0) {
        setenv("SHELL", candidate, 1);
        shell = getenv("SHELL");
    }
    if (!shell || access(shell, X_OK) != 0) {
        const char *fallbacks[] = {"/bin/zsh", "/usr/bin/zsh", "/bin/bash", "/usr/bin/bash", "/bin/sh"};
        for (size_t index = 0; index < sizeof(fallbacks) / sizeof(fallbacks[0]); index++) {
            if (join_path(candidate, prefix, fallbacks[index]) && access(candidate, X_OK) == 0) {
                setenv("SHELL", candidate, 1);
                shell = getenv("SHELL");
                break;
            }
        }
    }
    if (!getenv("GROK_SHELL") && shell && shell[0]) {
        setenv("GROK_SHELL", shell, 1);
    }

    if (!getenv("SSL_CERT_FILE")) {
        const char *certificates[] = {"/etc/ssl/cert.pem", "/etc/ssl/certs/ca-certificates.crt"};
        for (size_t index = 0; index < 2; index++) {
            if (join_path(candidate, prefix, certificates[index]) && access(candidate, R_OK) == 0) {
                setenv("SSL_CERT_FILE", candidate, 1);
                break;
            }
        }
    }

    if (!getenv("BROWSER") && join_path(candidate, prefix, "/usr/bin/uiopen") && access(candidate, X_OK) == 0) {
        setenv("BROWSER", candidate, 1);
    }

    /* Package-managed on iOS: never let upstream replace the signed binary with a macOS build. */
    setenv("GROK_DISABLE_AUTOUPDATER", "1", 1);
    setenv("GROK_AUTO_UPDATE", "0", 1);

    /* Point grok at the bootstrap-prefixed managed config when present. */
    if (!getenv("GROK_MANAGED_CONFIG") &&
        join_path(candidate, prefix, "/etc/grok/managed_config.toml") &&
        access(candidate, R_OK) == 0) {
        setenv("GROK_MANAGED_CONFIG", candidate, 1);
    }

    /* macOS Seatbelt profiles do not apply on custom-firmware iOS. */
    if (!getenv("GROK_SANDBOX")) {
        setenv("GROK_SANDBOX", "off", 1);
    }

    /* Avoid attempting macOS native pasteboard reads; OSC 52 carries terminal clipboard ops. */
    if (!getenv("GROK_CLIPBOARD_NO_NATIVE_READ")) {
        setenv("GROK_CLIPBOARD_NO_NATIVE_READ", "1", 1);
    }

    /* iGhostVT / iGhostty use libghostty's terminal core (same color & OSC 52 support as Ghostty). */
    const char *term_program = getenv("TERM_PROGRAM");
    if (term_program && (strcasecmp(term_program, "iGhostVT") == 0 || strcasecmp(term_program, "iGhostty") == 0)) {
        setenv("TERM_PROGRAM", "ghostty", 1);
    }
}

int main(int argc, char **argv) {
    if (argc >= 2 && strcmp(argv[1], "update") == 0) {
        fprintf(stderr, "%s is package-managed on iOS; update it with your package manager\n", OG_PROGRAM);
        return 1;
    }

    const char *prefix = bootstrap_prefix();
    if (!prefix) {
        fprintf(stderr, "%s: cannot resolve the custom firmware bootstrap root\n", OG_PROGRAM);
        return 127;
    }
    configure_environment(prefix);

    char executable[PATH_MAX];
    if (!join_path(executable, prefix, "/usr/libexec/" OG_PROGRAM "/" OG_PROGRAM)) return 127;
    argv[0] = executable;
    execv(executable, argv);
    int error = errno;
    fprintf(stderr, "%s: cannot execute %s: %s\n", OG_PROGRAM, executable, strerror(error));
    return error == ENOENT ? 127 : 126;
}
