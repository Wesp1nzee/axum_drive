use std::time::Duration;
use axum::{
    Router,
    http::Request,
    body::Body,
    middleware::from_fn
};
use tower::ServiceBuilder;
use tower_http::{
    compression::CompressionLayer,
    cors::{Any, CorsLayer},
    timeout::TimeoutLayer,
    trace::TraceLayer,
};

use crate::logging::{log_request, log_response, log_failure};
use crate::middleware::{security_headers_middleware, rate_limit_middleware};
use axum_client_ip::ClientIpSource;

pub const CSRF_HEADER: &str = "x-csrf-token";

pub fn build_cors_layer() -> CorsLayer {
    CorsLayer::new()
        .allow_methods([
            axum::http::Method::GET,
            axum::http::Method::POST,
            axum::http::Method::PUT,
        ])
        .allow_headers([
            axum::http::header::AUTHORIZATION,
            axum::http::header::ACCEPT,
            axum::http::header::CONTENT_TYPE,
            axum::http::HeaderName::from_static(CSRF_HEADER),
        ])
        .allow_origin(Any)
}

pub fn apply_common_layers<S>(app: Router<S>, cors: CorsLayer) -> Router<S>
where
    S: Clone + Send + Sync + 'static,
{
    let svc_builder = ServiceBuilder::new()
        .layer(
            TraceLayer::new_for_http()
                .make_span_with(|req: &Request<Body>| {
                    tracing::info_span!(
                        "http_request",
                        http.method = %req.method(),
                        http.url = %req.uri(),
                        http.version = ?req.version(),
                        otel.kind = "server",
                        otel.name = %format!("{} {}", req.method(), req.uri().path()),
                        http.status_code = tracing::field::Empty,
                        http.response_time_ms = tracing::field::Empty,
                        client.ip = tracing::field::Empty,
                    )
                })
                .on_request(log_request)
                .on_response(log_response)
                .on_failure(log_failure),
        )
        .layer(TimeoutLayer::new(Duration::from_secs(30)))
        .layer(CompressionLayer::new())
        .layer(cors)
        .layer(from_fn(security_headers_middleware))
        .layer(from_fn(rate_limit_middleware));

    app.layer(svc_builder).layer(ClientIpSource::ConnectInfo.into_extension())
}



