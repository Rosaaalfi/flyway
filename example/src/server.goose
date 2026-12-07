import http;
import plod;
import .app;

thread_fn worker(cfg: http::Config) {
    let e = plod::serve(cfg) {
        cx => handle(cx)
    };
    http::report(e);
}

fn main() {
    http::run(http::Config { port: 18081, .. }, worker);
}
