// GistPlugin.mm — NppGist for Nextpad++, macOS.
// Original Windows plugin by KvanTTT (Apache-2.0,
// https://github.com/KvanTTT/NppGist, ~120k downloads): create, open,
// update, rename and delete GitHub gists from the editor.
//
// Parity notes (frmManageGists.cs / GuiUtils.cs flows):
//   * Manage Gists window: "All Gists" root → gists → files (multi-file
//     gists); selecting the root arms "create new gist from the current
//     buffer"; selecting a single-file gist arms update-or-add; a changed
//     name on a file row arms update+rename; Delete on a gist row =
//     DELETE /gists/{id}, on a file row = PATCH {"files":{name:null}};
//     Rename prompts and PATCHes {"files":{old:{"filename":new}}};
//     pagination via /gists?page=N&per_page=M (GistsPerPage ini key,
//     default 30). Secret gists are tinted in the list.
//   * Open: fetches raw_url; with "Save to local" the file lands under
//     plugins/Config/NppGist/gists[/<gistId>]/<safe name> and opens via
//     NPPM_DOOPEN (replace/Save-As prompts as upstream); otherwise a new
//     document gets the content (SCI_SETTEXT — the Windows clipboard
//     work-around is unnecessary here) and the language is applied via
//     NPPM_SETCURRENTLANGTYPE where the host supports it (1.1.5+; a 0
//     return on older hosts is a harmless no-op).
//   * Token: Keychain (service "Nextpad++ NppGist") instead of the
//     DPAPI-encrypted ini value — a Windows-encrypted AccessToken= in the
//     ini cannot be decrypted here and is ignored.
//   * Divergences: no language popup for extension suggestion; the page
//     number is a label (prev/next), not an input; secret-gist colors are
//     a fixed system tint (ini color keys preserved untouched).

#include "NppPluginInterfaceMac.h"
#include "Scintilla.h"
#import <Cocoa/Cocoa.h>

#include <string>

#import "GistCore.h"

static const char *PLUGIN_NAME = "NppGist";
enum { MI_TOKEN = 0, MI_MANAGE, MI_ABOUT, MI_COUNT };

NppData  nppData;
FuncItem funcItem[MI_COUNT];

// --- host helpers --------------------------------------------------------------

namespace {

intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return nppData._sendMessage(nppData._nppHandle, msg, w, l);
}

NppHandle currentScintilla() {
    int which = -1;
    npp(NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    if (which == 0) return nppData._scintillaMainHandle;
    if (which == 1) return nppData._scintillaSecondHandle;
    return 0;
}

intptr_t sci(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    NppHandle h = currentScintilla();
    return h ? nppData._sendMessage(h, msg, w, l) : 0;
}

NSString *currentFileName() {
    char buf[1024] = {0};
    npp(NPPM_GETFILENAME, sizeof(buf), (intptr_t)buf);
    return [NSString stringWithUTF8String:buf] ?: @"";
}

NSString *currentDocumentText() {
    intptr_t len = sci(SCI_GETTEXTLENGTH);
    std::string s((size_t)len + 1, '\0');
    sci(SCI_GETTEXT, (uintptr_t)len + 1, (intptr_t)s.data());
    return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

// Windows LangType numbering (subset of Lists.GistNppLangs); the host knows
// these values on 1.1.5+, older hosts ignore the message.
int langTypeForGistLanguage(NSString *lang) {
    if (!lang.length) return -1;
    static NSDictionary<NSString *, NSNumber *> *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"Text": @0, @"PHP": @1, @"C": @2, @"C++": @3, @"C#": @4,
            @"Objective-C": @5, @"JAVA": @6, @"Java": @6, @"HTML": @8,
            @"XML": @9, @"Makefile": @10, @"Pascal": @11, @"Batchfile": @12,
            @"INI": @13, @"AsciiDoc": @14, @"ASP": @16, @"SQL": @17,
            @"Visual Basic": @18, @"JavaScript": @19, @"JSON": @19,
            @"CSS": @20, @"Perl": @21, @"Python": @22, @"Lua": @23,
            @"TeX": @24, @"FORTRAN": @25, @"Shell": @26, @"Tcl": @29,
            @"Common Lisp": @30, @"Scheme": @31, @"Assembly": @32,
            @"Diff": @33, @"PostScript": @35, @"Ruby": @36,
            @"Smalltalk": @37, @"VHDL": @38, @"AutoIt": @40, @"OCaml": @41,
            @"Ada": @42, @"Verilog": @43, @"Matlab": @44, @"Haskell": @45,
            @"Inno Setup": @46, @"CMake": @48, @"YAML": @49, @"COBOL": @50,
            @"D": @52, @"PowerShell": @53, @"R": @54,
            @"Java Server Pages": @55,
        };
    });
    NSNumber *n = map[lang];
    return n ? n.intValue : -1;
}

} // namespace

// --- Manage Gists window ----------------------------------------------------------

// Outline items: NSString placeholder for the root, Gist for gist rows,
// GistFile for file rows of multi-file gists.
static NSString *const kAllGistsItem = @"__ALL_GISTS__";

@interface GistManageController : NSObject <NSOutlineViewDataSource, NSOutlineViewDelegate>
- (void)show;
@end

@implementation GistManageController {
    NSPanel *_panel;
    NSOutlineView *_outline;
    NSTextField *_nameField, *_descField, *_linkField, *_createdLabel, *_updatedLabel,
        *_pageLabel, *_statusLabel;
    NSButton *_publicCheck, *_saveLocalCheck, *_closeCheck;
    NSButton *_openBtn, *_saveBtn, *_renameBtn, *_deleteBtn, *_prevBtn, *_nextBtn;
    NSMutableArray<Gist *> *_gists;
    NSMutableDictionary<NSString *, Gist *> *_gistById;
    int _page;
    BOOL _nextEnabled;
}

- (instancetype)init {
    if ((self = [super init])) {
        _gists = [NSMutableArray array];
        _gistById = [NSMutableDictionary dictionary];
        _page = 1;
    }
    return self;
}

- (int)perPage { return MAX(1, gistGetInt(@"GistsPerPage", 30)); }

- (void)buildIfNeeded {
    if (_panel) return;

    _outline = [[NSOutlineView alloc] init];
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"gist"];
    col.title = @"Gists";
    col.width = 240;
    [_outline addTableColumn:col];
    _outline.outlineTableColumn = col;
    _outline.headerView = nil;
    _outline.dataSource = self;
    _outline.delegate = self;
    _outline.target = self;
    _outline.doubleAction = @selector(openClicked:);
    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.hasVerticalScroller = YES;
    scroll.documentView = _outline;
    [scroll.widthAnchor constraintGreaterThanOrEqualToConstant:250].active = YES;
    [scroll.heightAnchor constraintGreaterThanOrEqualToConstant:320].active = YES;

    _prevBtn = [NSButton buttonWithTitle:@"◀" target:self action:@selector(prevClicked:)];
    _nextBtn = [NSButton buttonWithTitle:@"▶" target:self action:@selector(nextClicked:)];
    _pageLabel = [NSTextField labelWithString:@"page 1"];
    NSButton *refreshBtn = [NSButton buttonWithTitle:@"Refresh"
                                              target:self
                                              action:@selector(refreshClicked:)];
    NSStackView *pageRow =
        [NSStackView stackViewWithViews:@[ _prevBtn, _pageLabel, _nextBtn, refreshBtn ]];

    NSStackView *left = [NSStackView stackViewWithViews:@[ scroll, pageRow ]];
    left.orientation = NSUserInterfaceLayoutOrientationVertical;
    left.alignment = NSLayoutAttributeLeading;
    left.spacing = 6;

    _nameField = [NSTextField textFieldWithString:@""];
    _descField = [NSTextField textFieldWithString:@""];
    _linkField = [NSTextField textFieldWithString:@""];
    _linkField.editable = NO;
    _linkField.selectable = YES;
    NSButton *browseBtn = [NSButton buttonWithTitle:@"Open in Browser"
                                             target:self
                                             action:@selector(browseClicked:)];
    _createdLabel = [NSTextField labelWithString:@""];
    _updatedLabel = [NSTextField labelWithString:@""];
    _createdLabel.font = _updatedLabel.font =
        [NSFont systemFontOfSize:NSFont.smallSystemFontSize];

    _publicCheck = [NSButton checkboxWithTitle:@"Public gist" target:nil action:nil];
    _saveLocalCheck = [NSButton checkboxWithTitle:@"Save opened gists to local files"
                                           target:self
                                           action:@selector(saveLocalToggled:)];
    _closeCheck = [NSButton checkboxWithTitle:@"Close dialog after open/save"
                                       target:self
                                       action:@selector(closeToggled:)];

    _openBtn = [NSButton buttonWithTitle:@"Open" target:self action:@selector(openClicked:)];
    _saveBtn = [NSButton buttonWithTitle:@"Save" target:self action:@selector(saveClicked:)];
    _renameBtn = [NSButton buttonWithTitle:@"Rename" target:self action:@selector(renameClicked:)];
    _deleteBtn = [NSButton buttonWithTitle:@"Delete" target:self action:@selector(deleteClicked:)];
    NSButton *closeBtn = [NSButton buttonWithTitle:@"Close" target:self action:@selector(closePanel:)];
    NSStackView *btnRow = [NSStackView
        stackViewWithViews:@[ _openBtn, _saveBtn, _renameBtn, _deleteBtn, closeBtn ]];

    _statusLabel = [NSTextField wrappingLabelWithString:@""];
    _statusLabel.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _statusLabel.textColor = [NSColor secondaryLabelColor];
    [_statusLabel.widthAnchor constraintLessThanOrEqualToConstant:360].active = YES;

    NSStackView *right = [NSStackView stackViewWithViews:@[
        [NSTextField labelWithString:@"Gist file name:"], _nameField,
        [NSTextField labelWithString:@"Description:"], _descField,
        [NSTextField labelWithString:@"Link:"], _linkField, browseBtn,
        _createdLabel, _updatedLabel, _publicCheck, _saveLocalCheck, _closeCheck,
        btnRow, _statusLabel
    ]];
    right.orientation = NSUserInterfaceLayoutOrientationVertical;
    right.alignment = NSLayoutAttributeLeading;
    right.spacing = 6;
    [_nameField.widthAnchor constraintGreaterThanOrEqualToConstant:320].active = YES;
    [_descField.widthAnchor constraintGreaterThanOrEqualToConstant:320].active = YES;
    [_linkField.widthAnchor constraintGreaterThanOrEqualToConstant:320].active = YES;

    NSStackView *columns = [NSStackView stackViewWithViews:@[ left, right ]];
    columns.spacing = 12;
    columns.alignment = NSLayoutAttributeTop;
    columns.edgeInsets = NSEdgeInsetsMake(14, 14, 14, 14);

    _panel = [[NSPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, 680, 420)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                            NSWindowStyleMaskResizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    _panel.title = @"Manage Gists";
    _panel.releasedWhenClosed = NO;
    columns.translatesAutoresizingMaskIntoConstraints = NO;
    [_panel.contentView addSubview:columns];
    [NSLayoutConstraint activateConstraints:@[
        [columns.leadingAnchor constraintEqualToAnchor:_panel.contentView.leadingAnchor],
        [columns.trailingAnchor constraintLessThanOrEqualToAnchor:_panel.contentView.trailingAnchor],
        [columns.topAnchor constraintEqualToAnchor:_panel.contentView.topAnchor],
        [columns.bottomAnchor constraintLessThanOrEqualToAnchor:_panel.contentView.bottomAnchor],
    ]];
    [_panel setContentSize:columns.fittingSize];
}

- (void)show {
    [self buildIfNeeded];
    _saveLocalCheck.state = gistGetInt(@"SaveToLocal", 1) ? NSControlStateValueOn
                                                          : NSControlStateValueOff;
    _closeCheck.state = gistGetInt(@"CloseOpenDialog", 1) ? NSControlStateValueOn
                                                          : NSControlStateValueOff;
    _nameField.stringValue = currentFileName();
    _page = 1;
    [self reload];
    [_panel center];
    [_panel makeKeyAndOrderFront:nil];
}

- (void)setStatus:(NSString *)s { _statusLabel.stringValue = s ?: @""; }

- (void)reload {
    [self setStatus:@"Loading gists…"];
    int page = _page;
    gistListPage(page, self.perPage, ^(NSArray<Gist *> *gists, NSString *error) {
        if (error) {
            [self setStatus:error];
            return;
        }
        [self->_gists removeAllObjects];
        [self->_gistById removeAllObjects];
        for (Gist *g in gists) {
            [self->_gists addObject:g];
            self->_gistById[g.gistId] = g;
        }
        self->_nextEnabled = (int)gists.count >= self.perPage;
        self->_nextBtn.enabled = self->_nextEnabled;
        self->_prevBtn.enabled = self->_page > 1;
        self->_pageLabel.stringValue =
            [NSString stringWithFormat:@"page %d", self->_page];
        [self->_outline reloadData];
        [self->_outline expandItem:nil expandChildren:YES];
        [self setStatus:[NSString stringWithFormat:@"%zu gist(s)",
                                                   (size_t)self->_gists.count]];
        // select the root by default (create-new armed)
        NSInteger rootRow = [self->_outline rowForItem:kAllGistsItem];
        if (rootRow >= 0)
            [self->_outline selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)rootRow]
                        byExtendingSelection:NO];
    });
}

// --- outline data source: root -> gists -> files (multi-file only) ---

- (NSInteger)outlineView:(NSOutlineView *)ov numberOfChildrenOfItem:(id)item {
    if (!item) return 1;
    if (item == kAllGistsItem) return (NSInteger)_gists.count;
    if ([item isKindOfClass:Gist.class]) {
        Gist *g = item;
        return g.files.count > 1 ? (NSInteger)g.files.count : 0;
    }
    return 0;
}

- (id)outlineView:(NSOutlineView *)ov child:(NSInteger)index ofItem:(id)item {
    if (!item) return kAllGistsItem;
    if (item == kAllGistsItem) return _gists[(NSUInteger)index];
    Gist *g = item;
    return g.files[(NSUInteger)index];
}

- (BOOL)outlineView:(NSOutlineView *)ov isItemExpandable:(id)item {
    return [self outlineView:ov numberOfChildrenOfItem:item] > 0;
}

- (NSView *)outlineView:(NSOutlineView *)ov
     viewForTableColumn:(NSTableColumn *)col
                   item:(id)item {
    NSTableCellView *cell = [ov makeViewWithIdentifier:@"cell" owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] init];
        cell.identifier = @"cell";
        NSTextField *tf = [NSTextField labelWithString:@""];
        tf.translatesAutoresizingMaskIntoConstraints = NO;
        tf.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [cell addSubview:tf];
        cell.textField = tf;
        [NSLayoutConstraint activateConstraints:@[
            [tf.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2],
            [tf.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor],
            [tf.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        ]];
    }
    NSString *text = @"";
    NSColor *color = [NSColor labelColor];
    if (item == kAllGistsItem) {
        text = @"All Gists";
    } else if ([item isKindOfClass:Gist.class]) {
        Gist *g = item;
        text = g.displayName;
        if (!g.isPublic) color = [NSColor systemOrangeColor];   // secret tint
    } else if ([item isKindOfClass:GistFile.class]) {
        GistFile *f = item;
        text = f.filename;
        Gist *owner = [self gistOwning:f];
        if (owner && !owner.isPublic) color = [NSColor systemOrangeColor];
    }
    cell.textField.stringValue = text;
    cell.textField.textColor = color;
    return cell;
}

- (Gist *)gistOwning:(GistFile *)file {
    for (Gist *g in _gists)
        for (GistFile *f in g.files)
            if (f == file) return g;
    return nil;
}

// selection context, mirroring the TreeView key "gistId/filename"
- (Gist *)selectedGist:(GistFile **)outFile {
    id item = [_outline itemAtRow:_outline.selectedRow];
    if (outFile) *outFile = nil;
    if ([item isKindOfClass:Gist.class]) {
        Gist *g = item;
        if (outFile) *outFile = g.files.firstObject;
        return g;
    }
    if ([item isKindOfClass:GistFile.class]) {
        GistFile *f = item;
        if (outFile) *outFile = f;
        return [self gistOwning:f];
    }
    return nil;
}

- (void)outlineViewSelectionDidChange:(NSNotification *)note {
    id item = [_outline itemAtRow:_outline.selectedRow];
    if (item == kAllGistsItem) {
        _openBtn.enabled = NO;
        _deleteBtn.enabled = NO;
        _renameBtn.enabled = NO;
        _publicCheck.enabled = YES;
        _publicCheck.state = NSControlStateValueOff;
        _nameField.stringValue = currentFileName();
        _linkField.stringValue = @"";
        _createdLabel.stringValue = @"";
        _updatedLabel.stringValue = @"";
        return;
    }
    GistFile *file = nil;
    Gist *gist = [self selectedGist:&file];
    if (!gist) return;
    BOOL isGistRow = [item isKindOfClass:Gist.class];
    BOOL multi = gist.files.count > 1;
    _openBtn.enabled = !(isGistRow && multi);   // gist row of multi-file: open per file
    _deleteBtn.enabled = YES;
    _renameBtn.enabled = YES;
    _publicCheck.enabled = NO;
    _publicCheck.state = gist.isPublic ? NSControlStateValueOn : NSControlStateValueOff;
    _nameField.stringValue = file.filename ?: @"";
    _descField.stringValue = gist.gistDescription ?: @"";
    _createdLabel.stringValue =
        [NSString stringWithFormat:@"Created: %@", gist.createdAt];
    _updatedLabel.stringValue =
        [NSString stringWithFormat:@"Updated: %@", gist.updatedAt];
    if (multi && !isGistRow && file.filename.length) {
        NSString *frag = [[file.filename
            stringByReplacingOccurrencesOfString:@"[^a-zA-Z0-9]"
                                      withString:@"-"
                                         options:NSRegularExpressionSearch
                                           range:NSMakeRange(0, file.filename.length)]
            lowercaseString];
        _linkField.stringValue =
            [NSString stringWithFormat:@"%@#file-%@", gist.htmlUrl, frag];
    } else {
        _linkField.stringValue = gist.htmlUrl ?: @"";
    }
}

// --- actions ---

- (void)prevClicked:(id)sender {
    if (_page > 1) { _page--; [self reload]; }
}
- (void)nextClicked:(id)sender {
    if (_nextEnabled) { _page++; [self reload]; }
}
- (void)refreshClicked:(id)sender { [self reload]; }
- (void)closePanel:(id)sender { [_panel orderOut:nil]; }

- (void)browseClicked:(id)sender {
    if (_linkField.stringValue.length)
        [[NSWorkspace sharedWorkspace]
            openURL:[NSURL URLWithString:_linkField.stringValue]];
}

- (void)saveLocalToggled:(id)sender {
    gistSetInt(@"SaveToLocal", _saveLocalCheck.state == NSControlStateValueOn ? 1 : 0);
}
- (void)closeToggled:(id)sender {
    gistSetInt(@"CloseOpenDialog", _closeCheck.state == NSControlStateValueOn ? 1 : 0);
}

- (BOOL)confirm:(NSString *)question {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"NppGist";
    a.informativeText = question;
    [a addButtonWithTitle:@"Yes"];
    [a addButtonWithTitle:@"No"];
    return [a runModal] == NSAlertFirstButtonReturn;
}

- (void)maybeCloseAfterAction {
    if (_closeCheck.state == NSControlStateValueOn)
        [_panel orderOut:nil];
}

- (void)openClicked:(id)sender {
    GistFile *file = nil;
    Gist *gist = [self selectedGist:&file];
    if (!gist || !file) return;
    [self setStatus:@"Fetching…"];
    gistFetchRaw(file.rawUrl, ^(NSString *text, NSString *error) {
        if (error) { [self setStatus:error]; return; }
        [self setStatus:@""];
        if (self->_saveLocalCheck.state != NSControlStateValueOn) {
            npp(NPPM_MENUCOMMAND, 0, 41001 /*IDM_FILE_NEW*/);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(0.25 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                sci(SCI_SETTEXT, 0, (intptr_t)(text.UTF8String ?: ""));
                int lt = langTypeForGistLanguage(file.language);
                if (lt >= 0) npp(NPPM_SETCURRENTLANGTYPE, 0, lt);  // 1.1.5+
                [self maybeCloseAfterAction];
            });
            return;
        }
        // Save-to-local flow
        NSString *base = [gistConfigDir() stringByAppendingPathComponent:@"NppGist/gists"];
        NSString *dir = gist.files.count > 1
                            ? [base stringByAppendingPathComponent:gist.gistId]
                            : base;
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *name = (gist.files.count == 1 &&
                          [file.filename hasPrefix:@"gistfile"])
                             ? [@"gist-" stringByAppendingString:gist.gistId]
                             : file.filename;
        NSString *path =
            [dir stringByAppendingPathComponent:gistSafeFilename(name)];
        BOOL rewrite = YES, dontOpen = NO;
        NSFileManager *fm = [NSFileManager defaultManager];
        if ([fm fileExistsAtPath:path]) {
            NSString *existing = [NSString stringWithContentsOfFile:path
                                                           encoding:NSUTF8StringEncoding
                                                              error:nil];
            if ([existing isEqualToString:text]) {
                rewrite = NO;
            } else if (![self confirm:[NSString
                              stringWithFormat:@"Do you want to replace existing "
                                               @"file \"%@\"?",
                                               path.lastPathComponent]]) {
                NSSavePanel *sp = [NSSavePanel savePanel];
                sp.nameFieldStringValue = path.lastPathComponent;
                sp.directoryURL = [NSURL fileURLWithPath:dir];
                if ([sp runModal] == NSModalResponseOK)
                    path = sp.URL.path;
                else
                    dontOpen = YES;
            }
        }
        if (dontOpen) return;
        if (rewrite)
            [text writeToFile:path
                   atomically:YES
                     encoding:NSUTF8StringEncoding
                        error:nil];
        npp(NPPM_DOOPEN, 0, (intptr_t)path.UTF8String);
        [self maybeCloseAfterAction];
    });
}

- (void)saveClicked:(id)sender {
    id item = [_outline itemAtRow:_outline.selectedRow];
    NSString *name = _nameField.stringValue;
    if (!name.length) { [self setStatus:@"Gist file name is empty"]; return; }
    if (item == kAllGistsItem) {
        // create a new gist from the current document
        gistCreate(name, currentDocumentText(), _descField.stringValue,
                   _publicCheck.state == NSControlStateValueOn,
                   ^(Gist *g, NSString *error) {
            if (error) { [self setStatus:error]; return; }
            [self setStatus:[NSString stringWithFormat:@"Created \"%@\"", g.displayName]];
            if (self->_closeCheck.state == NSControlStateValueOn)
                [self->_panel orderOut:nil];
            else
                [self reload];
        });
        return;
    }
    GistFile *file = nil;
    Gist *gist = [self selectedGist:&file];
    if (!gist || !file) return;
    NSString *gistName = gist.displayName;
    BOOL sameName = [file.filename isEqualToString:name];
    NSString *question;
    NSDictionary *files;
    if (sameName) {
        question = gist.files.count == 1
            ? [NSString stringWithFormat:@"Do you want to update gist \"%@\"?", gistName]
            : [NSString stringWithFormat:@"Do you want to update file \"%@\" from gist \"%@\"?",
                                         file.filename, gistName];
        files = @{name: @{@"content": currentDocumentText()}};
    } else if (gist.files.count == 1) {
        // different name on a single-file gist adds a new file (upstream)
        question = nil;
        files = @{name: @{@"content": currentDocumentText()}};
    } else {
        question = [NSString
            stringWithFormat:@"Do you want to update and rename file \"%@\" to \"%@\" "
                             @"from gist \"%@\"?",
                             file.filename, name, gistName];
        files = @{file.filename: @{@"filename": name,
                                   @"content": currentDocumentText()}};
    }
    if (question && ![self confirm:question]) return;
    NSString *desc = [_descField.stringValue isEqualToString:gist.gistDescription]
                         ? nil
                         : _descField.stringValue;
    gistPatch(gist.gistId, files, desc, ^(Gist *g, NSString *error) {
        if (error) { [self setStatus:error]; return; }
        [self setStatus:@"Saved"];
        if (self->_closeCheck.state == NSControlStateValueOn)
            [self->_panel orderOut:nil];
        else
            [self reload];
    });
}

- (void)renameClicked:(id)sender {
    GistFile *file = nil;
    Gist *gist = [self selectedGist:&file];
    if (!gist || !file) return;
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"Rename gist file";
    NSTextField *input =
        [NSTextField textFieldWithString:file.filename ?: @""];
    input.frame = NSMakeRect(0, 0, 260, 24);
    a.accessoryView = input;
    [a addButtonWithTitle:@"OK"];
    [a addButtonWithTitle:@"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    NSString *newName = input.stringValue;
    if (!newName.length || [newName isEqualToString:file.filename]) return;
    gistPatch(gist.gistId, @{file.filename: @{@"filename": newName}}, nil,
              ^(Gist *g, NSString *error) {
        if (error) { [self setStatus:error]; return; }
        [self setStatus:@"Renamed"];
        [self reload];
    });
}

- (void)deleteClicked:(id)sender {
    id item = [_outline itemAtRow:_outline.selectedRow];
    GistFile *file = nil;
    Gist *gist = [self selectedGist:&file];
    if (!gist || !file) return;
    BOOL isFileChild = [item isKindOfClass:GistFile.class] && gist.files.count > 1;
    if (!isFileChild) {
        if (![self confirm:[NSString stringWithFormat:
                                         @"Do you want to delete gist \"%@\"?",
                                         file.filename]])
            return;
        gistDelete(gist.gistId, ^(NSString *error) {
            if (error) { [self setStatus:error]; return; }
            [self setStatus:@"Deleted"];
            [self reload];
        });
    } else {
        if (![self confirm:[NSString
                               stringWithFormat:@"Do you want to delete file \"%@\" "
                                                @"from gist \"%@\"?",
                                                file.filename,
                                                gist.files.firstObject.filename]])
            return;
        gistPatch(gist.gistId, @{file.filename: [NSNull null]}, nil,
                  ^(Gist *g, NSString *error) {
            if (error) { [self setStatus:error]; return; }
            [self setStatus:@"File deleted"];
            [self reload];
        });
    }
}

@end

// --- commands -----------------------------------------------------------------------

namespace {

GistManageController *g_manage = nil;

void enterAccessTokenCmd() {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"GitHub Access Token";
    a.informativeText =
        @"Personal access token with the \"gist\" scope. Stored in your "
        @"login Keychain (never in a settings file). Leave empty to remove.";
    NSSecureTextField *input = [[NSSecureTextField alloc] init];
    input.frame = NSMakeRect(0, 0, 320, 24);
    NSString *existing = gistToken();
    if (existing.length) input.placeholderString = @"(a token is currently stored)";
    a.accessoryView = input;
    [a addButtonWithTitle:@"Save"];
    [a addButtonWithTitle:@"Cancel"];
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    gistSetToken(input.stringValue);
}

void manageGistsCmd() {
    if (!gistToken().length) {
        enterAccessTokenCmd();
        if (!gistToken().length) return;
    }
    if (!g_manage) g_manage = [[GistManageController alloc] init];
    [g_manage show];
}

void aboutCmd() {
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"NppGist for Nextpad++";
    a.informativeText =
        @"Create, open, update, rename and delete GitHub gists from the "
        @"editor.\n\nToken: Plugins → NppGist → Access Token (stored in the "
        @"Keychain, \"gist\" scope).\n\nOriginal Windows plugin by KvanTTT "
        @"(Apache-2.0)\nhttps://github.com/KvanTTT/NppGist\n\n"
        @"macOS port v1.0.0";
    [a addButtonWithTitle:@"OK"];
    [a runModal];
}

} // namespace

// --- exports --------------------------------------------------------------------------

extern "C" {

NPP_EXPORT void setInfo(struct NppData data) {
    nppData = data;
    char buf[2048] = {0};
    npp(NPPM_GETPLUGINSCONFIGDIR, sizeof(buf), (intptr_t)buf);
    gistSettingsInit([NSString stringWithUTF8String:buf] ?: @"");
    // Adopt a PLAINTEXT AccessToken= from the ini (the Windows build kept a
    // DPAPI blob there, which cannot be decrypted here; a plaintext value is
    // a deliberate migration convenience). Against the real GitHub it moves
    // into the Keychain and is scrubbed from the file; with an ApiBase
    // override (Enterprise / test harness) it stays in memory only, so no
    // test credential ever lands in the login Keychain.
    NSString *iniTok = gistGetStr(@"AccessToken", nil);
    if (iniTok.length) {
        if ([gistApiBase() isEqualToString:@"https://api.github.com"]) {
            gistSetToken(iniTok);
            gistSetStr(@"AccessToken", nil);
        } else {
            gistSetTokenForTesting(iniTok);
        }
    }
}

NPP_EXPORT const char *getName(void) {
    return PLUGIN_NAME;
}

NPP_EXPORT FuncItem *getFuncsArray(int *nbF) {
    auto set = [](int i, const char *name, PFUNCPLUGINCMD fn) {
        memset(&funcItem[i], 0, sizeof(FuncItem));
        snprintf(funcItem[i]._itemName, sizeof(funcItem[i]._itemName), "%s", name);
        funcItem[i]._pFunc = fn;
    };
    set(MI_TOKEN, "Access Token", enterAccessTokenCmd);
    set(MI_MANAGE, "Manage Gists", manageGistsCmd);
    set(MI_ABOUT, "About", aboutCmd);
    *nbF = MI_COUNT;
    return funcItem;
}

NPP_EXPORT void beNotified(SCNotification *n) {
    if (!n) return;
    if (n->nmhdr.code == NPPN_TBMODIFICATION)
        npp(NPPM_ADDTOOLBARICON_FORDARKMODE,
            (uintptr_t)funcItem[MI_MANAGE]._cmdID, (intptr_t)"gist.png");
}

NPP_EXPORT intptr_t messageProc(uint32_t, uintptr_t, intptr_t) {
    return 1;
}

} // extern "C"
