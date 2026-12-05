// 从进程内部读 UI：菜单标题、以及找到账号/会员相关控件（无需辅助功能权限）
#import <Cocoa/Cocoa.h>
#include "util.h"
#import <objc/runtime.h>

static void walk_menu(NSMenu *m, int depth) {
    if (depth > 3) return;
    for (NSMenuItem *it in m.itemArray) {
        NSString *t = it.title ?: @"";
        if (t.length) uue_log("菜单%s: %s", it.hasSubmenu ? "+" : "", t.UTF8String);
        if (it.hasSubmenu) walk_menu(it.submenu, depth + 1);
    }
}

static void walk_views(NSView *v, int depth, int *hits) {
    if (depth > 12 || *hits > 40) return;
    if ([v isKindOfClass:[NSButton class]] || [v isKindOfClass:[NSTextField class]]) {
        NSString *s = nil;
        if ([v isKindOfClass:[NSButton class]]) s = [(NSButton *)v title];
        else {
            NSTextField *tf = (NSTextField *)v;
            s = tf.isEditable ? nil : tf.stringValue;
        }
        if (s.length && ([s containsString:@"会员"] || [s containsString:@"VIP"] || [s containsString:@"续费"] ||
                         [s containsString:@"开通"] || [s containsString:@"131"])) {
            uue_log("控件 %s @ %.0f,%.0f 尺寸 %.0fx%.0f: %s", class_getName([v class]),
                    v.frame.origin.x, v.frame.origin.y, v.frame.size.width, v.frame.size.height, s.UTF8String);
            (*hits)++;
        }
    }
    for (NSView *c in v.subviews) walk_views(c, depth + 1, hits);
}

static void click_at(NSWindow *w, NSPoint p) {
    NSTimeInterval t = [[NSProcessInfo processInfo] systemUptime];
    for (NSInteger type = NSEventTypeLeftMouseDown; type <= NSEventTypeLeftMouseUp; type++) {
        NSEvent *e = [NSEvent mouseEventWithType:(NSEventType)type location:p modifierFlags:0
                                       timestamp:t windowNumber:w.windowNumber context:nil
                                     eventNumber:0 clickCount:1 pressure:1.0];
        [w sendEvent:e];
        usleep(60000);
    }
}

void uue_poke_ui(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        uue_log("== 主菜单");
        walk_menu([NSApplication sharedApplication].mainMenu, 0);
        uue_log("== 窗口");
        NSWindow *main_w = nil;
        for (NSWindow *w in [NSApplication sharedApplication].windows)
            if (w.isVisible && w.frame.size.width > 600) main_w = w;
        if (main_w) {
            NSPoint pt = NSMakePoint(main_w.frame.size.width - 46, main_w.frame.size.height - 104);
            uue_log("点击账号区 窗口 %.0fx%.0f 点 %.0f,%.0f", main_w.frame.size.width, main_w.frame.size.height, pt.x, pt.y);
            click_at(main_w, pt);
        }
        int hits = 0;
        for (NSWindow *w in [NSApplication sharedApplication].windows) {
            uue_log("窗口 %s visible=%d frame=%.0fx%.0f", class_getName([w class]), w.isVisible,
                    w.frame.size.width, w.frame.size.height);
            if (w.isVisible && [w.contentView isKindOfClass:[NSView class]])
                walk_views(w.contentView, 0, &hits);
        }
    });
}
