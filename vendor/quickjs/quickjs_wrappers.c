#include "quickjs.h"

void JS_FreeValue_wrap(JSContext *ctx, JSValue v) {
    JS_FreeValue(ctx, v);
}

JSValue JS_NewCFunction_wrap(JSContext *ctx, JSCFunction *func, const char *name, int length) {
    return JS_NewCFunction(ctx, func, name, length);
}

JSValue JS_NewInt32_wrap(JSContext *ctx, int32_t val) {
    return JS_NewInt32(ctx, val);
}

JSValue JS_NewInt64_wrap(JSContext *ctx, int64_t val) {
    return JS_NewInt64(ctx, val);
}

JSValue JS_NewFloat64_wrap(JSContext *ctx, double d) {
    return JS_NewFloat64(ctx, d);
}

JSValue JS_NewBool_wrap(JSContext *ctx, JS_BOOL val) {
    return JS_NewBool(ctx, val);
}

JSValue JS_NewString_wrap(JSContext *ctx, const char *str) {
    return JS_NewString(ctx, str);
}
