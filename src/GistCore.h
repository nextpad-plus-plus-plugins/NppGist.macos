// GistCore — settings, Keychain token and the async GitHub Gists client.
// ObjC++ rewrite of NppGist's GitHubService.cs/AccessToken.cs (KvanTTT,
// Apache-2.0), on the GitHubRepoViewer.macos precedents: NSURLSession with
// main-queue completions (the Windows original blocked the UI thread),
// token in the Keychain instead of a DPAPI-encrypted ini value, and a
// settings-overridable API base ("ApiBase") for GitHub Enterprise and the
// offline test harness.
#pragma once

#import <Foundation/Foundation.h>

// --- settings (NppGist.ini, [Settings], same keys as Windows) ---
void gistSettingsInit(NSString *configDir);
NSString *gistGetStr(NSString *key, NSString *def);
int gistGetInt(NSString *key, int def);
void gistSetStr(NSString *key, NSString *value);   // nil removes
void gistSetInt(NSString *key, int value);
NSString *gistConfigDir(void);

// --- token (Keychain) ---
NSString *gistToken(void);
void gistSetToken(NSString *token);   // nil/empty deletes
// Test hook: in-memory token only — never touches the Keychain. Used by the
// offline harness so no test secret ever lands in the user's login keychain.
void gistSetTokenForTesting(NSString *token);

// --- models ---
@interface GistFile : NSObject
@property(copy) NSString *filename;
@property(copy) NSString *language;   // may be nil
@property(copy) NSString *rawUrl;
@end

@interface Gist : NSObject
@property(copy) NSString *gistId;
@property(copy) NSString *gistDescription;
@property(assign) BOOL isPublic;
@property(copy) NSString *htmlUrl;
@property(copy) NSString *createdAt;
@property(copy) NSString *updatedAt;
@property(strong) NSArray<GistFile *> *files;     // insertion order
- (GistFile *)firstNamedFile;                     // nil if all "gistfile*"
- (NSString *)displayName;                        // GetGistName parity
@end

// --- API (async, completions on the main queue) ---
typedef void (^GistListDone)(NSArray<Gist *> *gists, NSString *error);
typedef void (^GistDone)(Gist *gist, NSString *error);
typedef void (^GistTextDone)(NSString *text, NSString *error);
typedef void (^GistVoidDone)(NSString *error);

NSString *gistApiBase(void);          // default https://api.github.com
void gistListPage(int page, int perPage, GistListDone done);
void gistCreate(NSString *name, NSString *content, NSString *desc,
                BOOL isPublic, GistDone done);
// files: {name: content-or-NSNull} — NSNull deletes, @{@"filename": new}
// renames; pass through to the PATCH body's "files" object.
void gistPatch(NSString *gistId, NSDictionary *files, NSString *descOrNil,
               GistDone done);
void gistDelete(NSString *gistId, GistVoidDone done);
void gistFetchRaw(NSString *rawUrl, GistTextDone done);

Gist *gistFromJson(NSDictionary *json);   // exposed for the harness
NSString *gistSafeFilename(NSString *name);
