mod routers;
mod middleware;
mod state;
mod database;
pub mod csrf;
mod config;
mod logging;
mod server;
mod error;
pub mod http;
mod service;
mod models;

use axum::serve;
use tokio::net::TcpListener;
use tracing::info;
use std::net::SocketAddr;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    logging::setup_tracing().await;
    info!("Starting server initialization");

    let config = config::Config::from_env()?;
    let app = server::create_app(config.clone()).await?;
    let addr: SocketAddr = config.server_address.parse()?;
    let listener: TcpListener = TcpListener::bind(&addr).await?;
    info!("🚀 Starting server http://{}", addr);

    serve(listener, app.into_make_service_with_connect_info::<SocketAddr>()).await?;

    Ok(())
}

// use std::net::SocketAddr;
// use axum::{
//     extract::
//         Request,
//         http::StatusCode,
//     response::Response,
//     middleware::Next,
//     middleware::from_fn
// };
// use axum::{Router, routing::get};
// use axum_client_ip::{ClientIp, ClientIpSource};

// #[derive(serde::Deserialize)]
// struct Config {
//     ip_source: ClientIpSource,
// }

// async fn handler(ClientIp(ip): ClientIp) -> String {
//     ip.to_string()
// }
// pub async fn rate_limit_middleware(
//     ClientIp(ip): ClientIp,
//     request: Request,
//     next: Next,
// ) -> Result<Response, StatusCode> {
//     Ok(next.run(request).await)
// }

// #[tokio::main]
// async fn main() {
//     let config: Config = envy::from_env().unwrap();

//     let app = Router::new()
//         .route("/", get(handler))
//         .layer(from_fn(rate_limit_middleware))
//         .layer(config.ip_source.into_extension());

//     let addr = SocketAddr::from(([0, 0, 0, 0], 3000));
//     let listener = tokio::net::TcpListener::bind(&addr).await.unwrap();

//     println!("Listening on http://localhost:3000/");
//     axum::serve(
//         listener,
//         app.into_make_service_with_connect_info::<SocketAddr>(),
//     )
//     .await
//     .unwrap()
// }