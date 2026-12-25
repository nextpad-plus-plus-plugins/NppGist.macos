#import "GistCore.h"
#import <Security/Security.h>

// ── settings ────────────────────────────────────────────────────────────────

static NSMutableDictionary<NSString *, NSString *> *sValues;
static NSString *sIniPath;
static NSString *sConfigDir;

static void settingsSave(void) {
    if (!sIniPath) return;
    NSMutableString *out = [NSMutableString stringWithString:@"[Settings]\n"];
    for (NSString *key in
         [sValues.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [out appendFormat:@"%@=%@\n", key, sValues[key]];
    [out writeToFile:sIniPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

void gistSettingsInit(NSString *configDir) {
    sConfigDir = [configDir copy];
    sValues = [NSMutableDictionary dictionary];
    if (!configDir.length) return;
    sIniPath = [configDir stringByAppendingPathComponent:@"NppGist.ini"];
    NSString *text = [NSString stringWithContentsOfFile:sIniPath
                                               encoding:NSUTF8StringEncoding
                                                  error:nil];
    NSString *section = @"";
    for (NSString *rawLine in [text componentsSeparatedByString:@"\n"]) {
        NSString *line = [rawLine stringByTrimmingCharactersInSet:
                                      NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!line.length || [line hasPrefix:@";"]) continue;
        if ([line hasPrefix:@"["] && [line hasSuffix:@"]"]) {
            section = [line substringWithRange:NSMakeRange(1, line.length - 2)];
            continue;
        }
        NSRange eq = [line rangeOfString:@"="];
        if (eq.location == NSNotFound || ![section isEqualToString:@"Settings"])
            continue;
        sValues[[line substringToIndex:eq.location]] =
            [line substringFromIndex:eq.location + 1];
    }
}

NSString *gistConfigDir(void) { return sConfigDir; }

NSString *gistGetStr(NSString *key, NSString *def) {
    NSString *v = sValues[key];
    return v ?: def;
}
int gistGetInt(NSString *key, int def) {
    NSString *v = sValues[key];
    return v ? v.intValue : def;
}
void gistSetStr(NSString *key, NSString *value) {
    if (value)
        sValues[key] = value;
    else
        [sValues removeObjectForKey:key];
    settingsSave();
}
void gistSetInt(NSString *key, int value) {
    gistSetStr(key, [NSString stringWithFormat:@"%d", value]);
}

// ── token (Keychain) ────────────────────────────────────────────────────────

static NSString *const kKeychainService = @"Nextpad++ NppGist";
static NSString *const kKeychainAccount = @"github";
static NSString *sTokenCache;
static BOOL sTokenLoaded;

static NSMutableDictionary *keychainQuery(void) {
    return [@{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
              (__bridge id)kSecAttrService: kKeychainService,
              (__bridge id)kSecAttrAccount: kKeychainAccount} mutableCopy];
}

NSString *gistToken(void) {
    if (sTokenLoaded) return sTokenCache;
    sTokenLoaded = YES;
    NSMutableDictionary *q = keychainQuery();
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &result);
    if (st == errSecSuccess && result) {
        NSData *data = CFBridgingRelease(result);
        sTokenCache = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    }
    return sTokenCache;
}

void gistSetToken(NSString *token) {
    sTokenLoaded = YES;
    sTokenCache = token.length ? [token copy] : nil;
    NSMutableDictionary *q = keychainQuery();
    if (!sTokenCache) {
        SecItemDelete((__bridge CFDictionaryRef)q);
        return;
    }
    NSData *data = [sTokenCache dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *attrs = @{(__bridge id)kSecValueData: data};
    OSStatus st = SecItemUpdate((__bridge CFDictionaryRef)q,
                                (__bridge CFDictionaryRef)attrs);
    if (st == errSecItemNotFound) {
        q[(__bridge id)kSecValueData] = data;
        SecItemAdd((__bridge CFDictionaryRef)q, NULL);
    }
}

void gistSetTokenForTesting(NSString *token) {
    sTokenLoaded = YES;
    sTokenCache = token.length ? [token copy] : nil;
}

// ── models ──────────────────────────────────────────────────────────────────

@implementation GistFile
@end

@implementation Gist
- (GistFile *)firstNamedFile {
    for (GistFile *f in self.files)
        if (![f.filename hasPrefix:@"gistfile"]) return f;
    return nil;
}
- (NSString *)displayName {
    GistFile *named = [self firstNamedFile];
    return named ? named.filename
                 : [@"gist:" stringByAppendingString:(self.gistId ?: @"")];
}
@end

Gist *gistFromJson(NSDictionary *json) {
    if (![json isKindOfClass:NSDictionary.class]) return nil;
    Gist *g = [[Gist alloc] init];
    g.gistId = [json[@"id"] isKindOfClass:NSString.class] ? json[@"id"] : @"";
    g.gistDescription =
        [json[@"description"] isKindOfClass:NSString.class] ? json[@"description"] : @"";
    g.isPublic = [json[@"public"] boolValue];
    g.htmlUrl = [json[@"html_url"] isKindOfClass:NSString.class] ? json[@"html_url"] : @"";
    g.createdAt =
        [json[@"created_at"] isKindOfClass:NSString.class] ? json[@"created_at"] : @"";
    g.updatedAt =
        [json[@"updated_at"] isKindOfClass:NSString.class] ? json[@"updated_at"] : @"";
    NSMutableArray *files = [NSMutableArray array];
    NSDictionary *fd = json[@"files"];
    if ([fd isKindOfClass:NSDictionary.class]) {
        // keep a stable order: sort by filename (JSON objects are unordered)
        for (NSString *name in
             [fd.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSDictionary *f = fd[name];
            if (![f isKindOfClass:NSDictionary.class]) continue;
            GistFile *gf = [[GistFile alloc] init];
            gf.filename =
                [f[@"filename"] isKindOfClass:NSString.class] ? f[@"filename"] : name;
            gf.language =
                [f[@"language"] isKindOfClass:NSString.class] ? f[@"language"] : nil;
            gf.rawUrl =
                [f[@"raw_url"] isKindOfClass:NSString.class] ? f[@"raw_url"] : @"";
            [files addObject:gf];
        }
    }
    g.files = files;
    return g;
}

NSString *gistSafeFilename(NSString *name) {
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar c = [name characterAtIndex:i];
        if (c == '/' || c == ':' || c < 0x20)
            [out appendString:@"-"];
        else
            [out appendFormat:@"%C", c];
    }
    return out;
}

// ── API client ──────────────────────────────────────────────────────────────

NSString *gistApiBase(void) {
    NSString *base = gistGetStr(@"ApiBase", @"https://api.github.com");
    while ([base hasSuffix:@"/"]) base = [base substringToIndex:base.length - 1];
    return base;
}

static NSURLSession *session(void) {
    static NSURLSession *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *cfg =
            NSURLSessionConfiguration.ephemeralSessionConfiguration;
        cfg.timeoutIntervalForRequest = 30;
        cfg.HTTPAdditionalHeaders = @{@"User-Agent": @"NppGist/1.0"};
        s = [NSURLSession sessionWithConfiguration:cfg];
    });
    return s;
}

typedef void (^RawDone)(long status, NSData *body, NSString *transportError);

static void request(NSString *method, NSString *urlString, NSDictionary *jsonBody,
                    RawDone done) {
    NSURL *url = [NSURL URLWithString:urlString];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = method;
    [req setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    NSString *token = gistToken();
    if (token.length)
        [req setValue:[@"Bearer " stringByAppendingString:token]
             forHTTPHeaderField:@"Authorization"];
    if (jsonBody) {
        req.HTTPBody = [NSJSONSerialization dataWithJSONObject:jsonBody
                                                       options:0
                                                         error:nil];
        [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }
    NSURLSessionDataTask *task = [session()
        dataTaskWithRequest:req
          completionHandler:^(NSData *data, NSURLResponse *resp, NSError *error) {
            long status = [resp isKindOfClass:NSHTTPURLResponse.class]
                              ? ((NSHTTPURLResponse *)resp).statusCode
                              : 0;
            dispatch_async(dispatch_get_main_queue(), ^{
                done(status, data, error ? error.localizedDescription : nil);
            });
          }];
    [task resume];
}

static NSString *apiError(long status, NSData *body, NSString *transport) {
    if (transport.length) return transport;
    if (status >= 200 && status < 300) return nil;
    NSString *message = nil;
    NSDictionary *json = body ? [NSJSONSerialization JSONObjectWithData:body
                                                                options:0
                                                                  error:nil]
                              : nil;
    if ([json isKindOfClass:NSDictionary.class] &&
        [json[@"message"] isKindOfClass:NSString.class])
        message = json[@"message"];
    return message.length
               ? [NSString stringWithFormat:@"HTTP %ld: %@", status, message]
               : [NSString stringWithFormat:@"HTTP %ld", status];
}

void gistListPage(int page, int perPage, GistListDone done) {
    NSString *url = [NSString stringWithFormat:@"%@/gists?page=%d&per_page=%d",
                                               gistApiBase(), page, perPage];
    request(@"GET", url, nil, ^(long status, NSData *body, NSString *transport) {
        NSString *err = apiError(status, body, transport);
        if (err) { done(nil, err); return; }
        NSArray *arr = body ? [NSJSONSerialization JSONObjectWithData:body
                                                              options:0
                                                                error:nil]
                            : nil;
        NSMutableArray<Gist *> *gists = [NSMutableArray array];
        if ([arr isKindOfClass:NSArray.class])
            for (id item in arr) {
                Gist *g = gistFromJson(item);
                if (g.gistId.length) [gists addObject:g];
            }
        done(gists, nil);
    });
}

static void gistSingle(NSString *method, NSString *url, NSDictionary *body,
                       GistDone done) {
    request(method, url, body, ^(long status, NSData *data, NSString *transport) {
        NSString *err = apiError(status, data, transport);
        if (err) { done(nil, err); return; }
        NSDictionary *json = data ? [NSJSONSerialization JSONObjectWithData:data
                                                                    options:0
                                                                      error:nil]
                                  : nil;
        done(gistFromJson(json), nil);
    });
}

void gistCreate(NSString *name, NSString *content, NSString *desc,
                BOOL isPublic, GistDone done) {
    NSDictionary *body = @{
        @"description": desc ?: @"",
        @"public": @(isPublic),
        @"files": @{name ?: @"file.txt": @{@"content": content ?: @""}}
    };
    gistSingle(@"POST", [gistApiBase() stringByAppendingString:@"/gists"], body, done);
}

void gistPatch(NSString *gistId, NSDictionary *files, NSString *descOrNil,
               GistDone done) {
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    if (descOrNil) body[@"description"] = descOrNil;
    if (files) body[@"files"] = files;
    NSString *url =
        [NSString stringWithFormat:@"%@/gists/%@", gistApiBase(), gistId];
    gistSingle(@"PATCH", url, body, done);
}

void gistDelete(NSString *gistId, GistVoidDone done) {
    NSString *url =
        [NSString stringWithFormat:@"%@/gists/%@", gistApiBase(), gistId];
    request(@"DELETE", url, nil, ^(long status, NSData *body, NSString *transport) {
        done(apiError(status, body, transport));
    });
}

void gistFetchRaw(NSString *rawUrl, GistTextDone done) {
    request(@"GET", rawUrl, nil, ^(long status, NSData *body, NSString *transport) {
        NSString *err = apiError(status, body, transport);
        if (err) { done(nil, err); return; }
        NSString *text =
            body ? [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding]
                 : @"";
        done(text ?: @"", nil);
    });
}
