// Offline harness for GistCore: spins a loopback HTTP stub that speaks just
// enough of the GitHub Gists API and drives the real client against it.
// No external network; no Keychain writes (in-memory test token).
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>
#include <string>
#include <vector>

#import "GistCore.h"

static int fails = 0;
static void P(bool ok, const char *what) {
    printf("[%s] %s\n", ok ? "PASS" : "FAIL", what);
    if (!ok) fails++;
}

// --- minimal blocking HTTP server on a background queue ---

struct Captured {
    std::string method, path, body, auth;
};
static std::vector<Captured> gRequests;

static std::string gListJson;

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
    // read until headers complete, then honor Content-Length
    size_t headerEnd = std::string::npos;
    size_t contentLen = 0;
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
        if (headerEnd != std::string::npos &&
            req.size() >= headerEnd + 4 + contentLen)
            break;
    }
    if (headerEnd == std::string::npos) { close(fd); return; }

    Captured c;
    size_t sp1 = req.find(' ');
    size_t sp2 = req.find(' ', sp1 + 1);
    c.method = req.substr(0, sp1);
    c.path = req.substr(sp1 + 1, sp2 - sp1 - 1);
    c.body = req.substr(headerEnd + 4);
    size_t ah = req.find("Authorization:");
    if (ah != std::string::npos && ah < headerEnd) {
        size_t eol = req.find("\r\n", ah);
        c.auth = req.substr(ah + 15, eol - ah - 15);
    }
    gRequests.push_back(c);

    if (c.method == "GET" && c.path.rfind("/gists?", 0) == 0) {
        respond(fd, "200 OK", gListJson);
    } else if (c.method == "POST" && c.path == "/gists") {
        respond(fd, "201 Created",
                "{\"id\":\"newid\",\"description\":\"d\",\"public\":true,"
                "\"html_url\":\"https://gist.github.com/newid\","
                "\"created_at\":\"2026-12-25T00:00:00Z\","
                "\"updated_at\":\"2026-12-25T00:00:00Z\","
                "\"files\":{\"created.txt\":{\"filename\":\"created.txt\","
                "\"raw_url\":\"http://x/raw\"}}}");
    } else if (c.method == "PATCH" && c.path == "/gists/abc") {
        respond(fd, "200 OK",
                "{\"id\":\"abc\",\"public\":false,"
                "\"files\":{\"renamed.txt\":{\"filename\":\"renamed.txt\","
                "\"raw_url\":\"http://x/raw2\"}}}");
    } else if (c.method == "DELETE" && c.path == "/gists/abc") {
        respond(fd, "204 No Content", "");
    } else if (c.method == "GET" && c.path == "/raw/one.txt") {
        respond(fd, "200 OK", "hello raw content");
    } else if (c.method == "GET" && c.path.rfind("/gists?page=9", 0) == 0) {
        respond(fd, "200 OK", "[]");
    } else {
        respond(fd, "404 Not Found", "{\"message\":\"Not Found\"}");
    }
    close(fd);
}

static int startServer(void) {
    int srv = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    bind(srv, (sockaddr *)&addr, sizeof(addr));
    listen(srv, 8);
    socklen_t len = sizeof(addr);
    getsockname(srv, (sockaddr *)&addr, &len);
    int port = ntohs(addr.sin_port);
    dispatch_async(
        dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
          while (true) {
              int fd = accept(srv, NULL, NULL);
              if (fd < 0) break;
              handleClient(fd);
          }
        });
    return port;
}

// run the main runloop until flag set or timeout
static bool waitFor(BOOL *done, double seconds) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!*done && [deadline timeIntervalSinceNow] > 0)
        [[NSRunLoop mainRunLoop]
            runMode:NSDefaultRunLoopMode
         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return *done;
}

int main() {
    @autoreleasepool {
        int port = startServer();
        NSString *base = [NSString stringWithFormat:@"http://127.0.0.1:%d", port];

        NSString *tmp = [NSTemporaryDirectory()
            stringByAppendingPathComponent:@"gist-harness"];
        [[NSFileManager defaultManager] createDirectoryAtPath:tmp
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        gistSettingsInit(tmp);
        gistSetStr(@"ApiBase", base);
        gistSetTokenForTesting(@"testtoken123");
        P([gistApiBase() isEqualToString:base], "ApiBase override respected");

        gListJson =
            "[{\"id\":\"abc\",\"description\":\"multi\",\"public\":false,"
            "\"html_url\":\"https://gist.github.com/abc\","
            "\"created_at\":\"2026-01-01T00:00:00Z\","
            "\"updated_at\":\"2026-01-02T00:00:00Z\","
            "\"files\":{"
            "\"b.txt\":{\"filename\":\"b.txt\",\"language\":\"Text\","
            "\"raw_url\":\"" + std::string(base.UTF8String) + "/raw/one.txt\"},"
            "\"a.txt\":{\"filename\":\"a.txt\",\"language\":\"Text\","
            "\"raw_url\":\"" + std::string(base.UTF8String) + "/raw/one.txt\"}}},"
            "{\"id\":\"xyz\",\"public\":true,"
            "\"html_url\":\"https://gist.github.com/xyz\","
            "\"created_at\":\"2026-02-01T00:00:00Z\","
            "\"updated_at\":\"2026-02-02T00:00:00Z\","
            "\"files\":{\"gistfile1.txt\":{\"filename\":\"gistfile1.txt\","
            "\"language\":\"Python\","
            "\"raw_url\":\"" + std::string(base.UTF8String) + "/raw/one.txt\"}}}]";

        // list
        __block BOOL done = NO;
        __block NSArray<Gist *> *got = nil;
        __block NSString *gotErr = nil;
        gistListPage(1, 30, ^(NSArray<Gist *> *gists, NSString *error) {
          got = gists;
          gotErr = error;
          done = YES;
        });
        P(waitFor(&done, 5) && !gotErr, "list page returns");
        P(got.count == 2, "two gists parsed");
        Gist *multi = got.firstObject;
        P(multi.files.count == 2 && !multi.isPublic, "multi-file secret gist parsed");
        P([multi.files[0].filename isEqualToString:@"a.txt"],
          "files sorted for stable order");
        Gist *single = got.lastObject;
        P([[single displayName] isEqualToString:@"gist:xyz"],
          "unnamed gist display name = gist:<id>");
        P(!gRequests.empty() &&
              gRequests[0].auth.find("Bearer testtoken123") != std::string::npos,
          "Authorization header sent");
        P(gRequests[0].path.find("per_page=30") != std::string::npos,
          "per_page honored");

        // raw fetch
        done = NO;
        __block NSString *raw = nil;
        gistFetchRaw(multi.files[0].rawUrl, ^(NSString *text, NSString *error) {
          raw = text;
          done = YES;
        });
        P(waitFor(&done, 5) && [raw isEqualToString:@"hello raw content"],
          "raw fetch returns body");

        // create
        done = NO;
        __block Gist *created = nil;
        gistCreate(@"created.txt", @"content here", @"d", YES,
                   ^(Gist *g, NSString *error) {
          created = g;
          done = YES;
        });
        P(waitFor(&done, 5) && [created.gistId isEqualToString:@"newid"],
          "create POSTs and parses the new gist");
        {
            const Captured &c = gRequests.back();
            P(c.method == "POST" &&
                  c.body.find("\"content here\"") != std::string::npos &&
                  c.body.find("\"public\":true") != std::string::npos,
              "create body carries content + public");
        }

        // patch rename
        done = NO;
        gistPatch(@"abc", @{@"old.txt": @{@"filename": @"renamed.txt"}}, nil,
                  ^(Gist *g, NSString *error) {
          done = YES;
        });
        P(waitFor(&done, 5), "patch returns");
        {
            const Captured &c = gRequests.back();
            P(c.method == "PATCH" &&
                  c.body.find("\"filename\":\"renamed.txt\"") != std::string::npos,
              "rename PATCH body shape");
        }

        // patch delete-file (NSNull -> null)
        done = NO;
        gistPatch(@"abc", @{@"old.txt": [NSNull null]}, nil,
                  ^(Gist *g, NSString *error) {
          done = YES;
        });
        P(waitFor(&done, 5), "file-delete patch returns");
        {
            const Captured &c = gRequests.back();
            P(c.body.find("\"old.txt\":null") != std::string::npos,
              "file-delete PATCH sends null");
        }

        // delete gist
        done = NO;
        __block NSString *delErr = @"x";
        gistDelete(@"abc", ^(NSString *error) {
          delErr = error;
          done = YES;
        });
        P(waitFor(&done, 5) && delErr == nil, "DELETE gist returns 204 ok");

        // error surface
        done = NO;
        __block NSString *err404 = nil;
        gistFetchRaw([base stringByAppendingString:@"/nope"],
                     ^(NSString *text, NSString *error) {
          err404 = error;
          done = YES;
        });
        P(waitFor(&done, 5) &&
              [err404 containsString:@"404"] && [err404 containsString:@"Not Found"],
          "API error carries status + message");

        // safe filename
        P([gistSafeFilename(@"a/b:c.txt") isEqualToString:@"a-b-c.txt"],
          "safe filename replaces separators");

        printf("RESULT: %s (%d failures)\n", fails == 0 ? "ALL PASS" : "FAILURES",
               fails);
        return fails == 0 ? 0 : 1;
    }
}
