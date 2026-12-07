import plod;

struct ApiVersion { laravel: const u8[:] }

fn format(out: u8[>..]&, version: const ApiVersion&) {
    plod::format_fields(out, version);
}

fn handle(cx) {
    plod::routes(cx) {
        cx =>
        plod::get(cx, "/") {
            plod::bytes(cx, 200, "text/html; charset=utf-8",
                "<!doctype html><html><head><title>Laravel Goose</title></head><body><h1>FRAMEWORK STARTER</h1></body></html>");
        };
        plod::get(cx, "/api/version") {
            plod::json(cx, 200, ApiVersion { laravel: "0.0.1-alpha" });
        };
    };
}
