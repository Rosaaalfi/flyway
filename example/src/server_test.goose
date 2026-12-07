import std;
import http;
import plod;
import .app;

fn main() {
    let welcome = plod::serve_one("GET / HTTP/1.1\r\n\r\n") {
        cx => handle(cx)
    };
    assert(find(welcome, "200 OK") >= 0);
    assert(find(welcome, "Content-Type: text/html; charset=utf-8") >= 0);
    assert(find(welcome, "<title>Laravel Goose</title>") >= 0);
    assert(find(welcome, "FRAMEWORK STARTER") >= 0);

    let version = plod::serve_one("GET /api/version HTTP/1.1\r\n\r\n") {
        cx => handle(cx)
    };
    assert(find(version, "200 OK") >= 0);
    assert(find(version, "application/json") >= 0);
    assert(find(version, "laravel") >= 0);
    assert(find(version, "0.0.1-alpha") >= 0);

    print("Laravel Goose reference API test ok");
}
