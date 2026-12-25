// Throwaway in-app probe for NppGist.macos. Compiled by the fork, RUN BY THE
// ORCHESTRATOR ONLY. Log: /tmp/claude-502/cs-probe/gist-probe.log.
//
// The probe embeds the same loopback GitHub stub as the offline harness on
// FIXED port 56177; the orchestrator seeds plugins/Config/NppGist.ini with
//   [Settings]
//   ApiBase=http://127.0.0.1:56177
//   AccessToken=probetoken
//   SaveToLocal=1
// before launch (the plugin adopts the token in-memory only for overridden
// bases — nothing touches the Keychain). No real network.
#import <Cocoa/Cocoa.h>
#include "Scintilla.h"
#include "NppPluginInterfaceMac.h"
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>
#include <sys/stat.h>

static NppData g_npp;
static FILE *g_log = nullptr;
static int g_fail = 0;

#define DIR_ "/tmp/claude-502/cs-probe"
#define PORT_ 56177

static void P(bool ok, const char *what) {
    if (!ok) g_fail++;
    fprintf(g_log, "[%s] %s\n", ok ? "PASS" : "FAIL", what);
    fflush(g_log);
}
static intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return g_npp._sendMessage(g_npp._nppHandle, msg, w, l);
}
static intptr_t sci(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    int which = -1;
    npp(NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    NppHandle h = which == 0 ? g_npp._scintillaMainHandle
                : which == 1 ? g_npp._scintillaSecondHandle : 0;
    return h ? g_npp._sendMessage(h, msg, w, l) : 0;
}
static void touch(const char *p) { FILE *f = fopen(p, "w"); if (f) fclose(f); }

// --- embedded stub server ---

struct Captured { std::string method, path, body; };
static std::vector<Captured> gReqs;

static void respond(int fd, const char *status, const std::string &body) {
    char head[256];
    snprintf(head, sizeof(head),
             "HTTP/1.1 %s\r\nContent-Type: application/json\r\n"
             "Content-Length: %zu\r\nConnection: close\r\n\r\n",
             status, body.size());
    write(fd, head, strlen(head));
    write(fd, body.data(), body.size());
}

static void handleClient(int fd) {
    std::string req;
    char buf[65536];
    ssize_t n;
    size_t headerEnd = std::string::npos, contentLen = 0;
    while ((n = read(fd, buf, sizeof(buf))) > 0) {
        req.append(buf, (size_t)n);
        if (headerEnd == std::string::npos) {
            headerEnd = req.find("\r\n\r\n");
            if (headerEnd != std::string::npos) {
                size_t cl = req.find("Content-Length:");
                if (cl != std::string::npos && cl < headerEnd)
                    contentLen = (size_t)atoi(req.c_str() + cl + 15);
            }
        }
        if (headerEnd != std::string::npos && req.size() >= headerEnd + 4 + contentLen)
            break;
    }
    if (headerEnd == std::string::npos) { close(fd); return; }
    Captured c;
    size_t sp1 = req.find(' ');
    size_t sp2 = req.find(' ', sp1 + 1);
    c.method = req.substr(0, sp1);
    c.path = req.substr(sp1 + 1, sp2 - sp1 - 1);
    c.body = req.substr(headerEnd + 4);
    gReqs.push_back(c);

    std::string base = "http://127.0.0.1:56177";
    if (c.method == "GET" && c.path.rfind("/gists?", 0) == 0) {
        respond(fd, "200 OK",
                "[{\"id\":\"abc\",\"description\":\"multi\",\"public\":false,"
                "\"html_url\":\"https://gist.github.com/abc\","
                "\"created_at\":\"2026-01-01T00:00:00Z\","
                "\"updated_at\":\"2026-01-02T00:00:00Z\","
                "\"files\":{\"a.txt\":{\"filename\":\"a.txt\",\"language\":\"Text\","
                "\"raw_url\":\"" + base + "/raw/one.txt\"},"
                "\"b.txt\":{\"filename\":\"b.txt\",\"language\":\"Text\","
                "\"raw_url\":\"" + base + "/raw/one.txt\"}}},"
                "{\"id\":\"xyz\",\"public\":true,"
                "\"html_url\":\"https://gist.github.com/xyz\","
                "\"created_at\":\"2026-02-01T00:00:00Z\","
                "\"updated_at\":\"2026-02-02T00:00:00Z\","
                "\"files\":{\"hello.py\":{\"filename\":\"hello.py\","
                "\"language\":\"Python\","
                "\"raw_url\":\"" + base + "/raw/one.txt\"}}}]");
    } else if (c.method == "GET" && c.path == "/raw/one.txt") {
        respond(fd, "200 OK", "hello raw content");
    } else if (c.method == "POST" && c.path == "/gists") {
        respond(fd, "201 Created",
                "{\"id\":\"newid\",\"public\":true,"
                "\"files\":{\"probe-created.txt\":{\"filename\":\"probe-created.txt\","
                "\"raw_url\":\"" + base + "/raw/one.txt\"}}}");
    } else {
        respond(fd, "404 Not Found", "{\"message\":\"Not Found\"}");
    }
    close(fd);
}

static void startServer(void) {
    int srv = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(PORT_);
    if (bind(srv, (sockaddr *)&addr, sizeof(addr)) != 0) return;
    listen(srv, 8);
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        while (true) {
            int fd = accept(srv, NULL, NULL);
            if (fd < 0) break;
            handleClient(fd);
        }
    });
}

// --- UI discovery ---

static void collect(NSView *root, NSMutableArray *into) {
    [into addObject:root];
    for (NSView *s in root.subviews) collect(s, into);
}
static id findViewOfClass(Class cls) {
    for (NSWindow *w in [NSApp windows]) {
        if (!w.contentView || !w.visible) continue;
        NSMutableArray *vs = [NSMutableArray array];
        collect(w.contentView, vs);
        for (NSView *v in vs)
            if ([v isKindOfClass:cls]) return v;
    }
    return nil;
}
static NSButton *buttonTitled(NSString *title) {
    for (NSWindow *w in [NSApp windows]) {
        if (!w.contentView || !w.visible) continue;
        NSMutableArray *vs = [NSMutableArray array];
        collect(w.contentView, vs);
        for (NSView *v in vs)
            if ([v isKindOfClass:NSButton.class] &&
                [((NSButton *)v).title isEqualToString:title])
                return (NSButton *)v;
    }
    return nil;
}
static BOOL clickPluginItem(NSString *pluginName, NSString *itemTitle) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        if (!top.submenu || ![top.submenu.title isEqualToString:@"Plugins"]) continue;
        for (NSMenuItem *p in top.submenu.itemArray) {
            if (![p.title isEqualToString:pluginName]) continue;
            for (NSMenuItem *cmd in p.submenu.itemArray)
                if ([cmd.title isEqualToString:itemTitle])
                    return [NSApp sendAction:cmd.action to:cmd.target from:cmd];
        }
    }
    return NO;
}

static void runStep(int step);
static void next(int step, double delay) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ runStep(step); });
}

static void runStep(int step) {
    switch (step) {
    case 0: {
        g_log = fopen(DIR_ "/gist-probe.log", "w");
        if (!g_log) return;
        // keeper tab so closing our opened gist tab can't empty the bar
        std::string keeper = std::string(DIR_) + "/gist-keeper.txt";
        FILE *f = fopen(keeper.c_str(), "w");
        if (f) { fputs("keeper", f); fclose(f); }
        npp(NPPM_DOOPEN, 0, (intptr_t)keeper.c_str());
        P(clickPluginItem(@"NppGist", @"Manage Gists"), "Manage Gists invoked");
        next(1, 2.0);
        break;
    }
    case 1: {
        NSOutlineView *ov = (NSOutlineView *)findViewOfClass(NSOutlineView.class);
        P(ov != nil, "Manage Gists outline found (no token prompt — ini adopted)");
        if (!ov) { next(9, 0.1); break; }
        fprintf(g_log, "  outline rows: %ld\n", (long)ov.numberOfRows);
        // rows: All Gists, a.txt(gist abc)+2 children, gist:xyz... expanded:
        // root + 2 gists + 2 files of abc = 5
        P(ov.numberOfRows == 5, "stub gists + files listed (5 rows expanded)");
        bool sawList = false;
        for (auto &r : gReqs)
            if (r.method == "GET" && r.path.rfind("/gists?", 0) == 0) sawList = true;
        P(sawList, "stub served the list request");
        // select the single-file gist row (the last top-level one)
        NSInteger target = -1;
        for (NSInteger r = 0; r < ov.numberOfRows; r++) {
            NSTableCellView *cell = [ov viewAtColumn:0 row:r makeIfNecessary:YES];
            if ([cell isKindOfClass:NSTableCellView.class] &&
                [cell.textField.stringValue isEqualToString:@"hello.py"])
                target = r;
        }
        P(target >= 0, "single-file gist row present");
        if (target < 0) { next(9, 0.1); break; }
        [ov selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)target]
            byExtendingSelection:NO];
        NSButton *open = buttonTitled(@"Open");
        P(open != nil && open.enabled, "Open button armed");
        if (open) [open performClick:nil];
        next(2, 2.0);
        break;
    }
    case 2: {
        char path[2048] = {0};
        npp(NPPM_GETFULLCURRENTPATH, sizeof(path), (intptr_t)path);
        fprintf(g_log, "  current after Open: '%s'\n", path);
        P(strstr(path, "hello.py") != nullptr, "gist opened as a local file tab");
        intptr_t len = sci(SCI_GETTEXTLENGTH);
        std::string text((size_t)len + 1, '\0');
        sci(SCI_GETTEXT, (uintptr_t)len + 1, (intptr_t)text.data());
        P(strstr(text.c_str(), "hello raw content") != nullptr,
          "tab holds the raw gist content");
        next(9, 0.3);
        break;
    }
    case 9: {
        sci(SCI_SETSAVEPOINT);
        npp(NPPM_MENUCOMMAND, 0, 41003 /*IDM_FILE_CLOSE*/);
        next(10, 0.8);
        break;
    }
    case 10: {
        fprintf(g_log, "RESULT: %s\n", g_fail == 0 ? "ALL PASS" : "FAILURES");
        fclose(g_log);
        g_log = nullptr;
        touch(DIR_ "/gist-probe-done");
        break;
    }
    }
}

static void noop(void) {}
static FuncItem g_items[1];

NPP_EXPORT void setInfo(struct NppData d) {
    g_npp = d;
    startServer();   // up before anyone opens Manage Gists
}
NPP_EXPORT const char *getName(void) { return "GistProbe"; }
NPP_EXPORT FuncItem *getFuncsArray(int *count) {
    strncpy(g_items[0]._itemName, "GistProbe noop", sizeof(g_items[0]._itemName) - 1);
    g_items[0]._pFunc = noop;
    *count = 1;
    return g_items;
}
NPP_EXPORT void beNotified(SCNotification *n) {
    if (n && n->nmhdr.code == NPPN_READY) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ runStep(0); });
    }
}
NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) { return 1; }
