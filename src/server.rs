use axum::{
    Router,
    routing::{get, post, put},
    middleware::from_fn
};
use axum::middleware::from_fn_with_state;
use tower_cookies::CookieManagerLayer;
use tower_http::services::ServeDir;
 
use tracing::info;
use std::sync::Arc;
use crate::config::Config;
use crate::routers::error::handle_404;
use crate::routers::client::{
    web::{
        serve_index, 
        polinec_page
    },
    api::{
        get_csrf_token, 
        accept_form
    },
};
use crate::routers::admin::{
    web::{admin_dashboard, 
        admin_login
    },
    auth::{
        admin_login_handler, 
        admin_logout_handler, 
        admin_auth_middleware
    },
    api::{
        create_contact_submission, 
        post_admin_dashboard, 
        get_admin_statistics, 
        update_admin_status,
        get_submission_comments,
        crate_submission_comment,
        get_admin_stats
    },
};
use crate::http::layers::{apply_common_layers, build_cors_layer};
use crate::state::AppState;
use crate::database::setup::{setup_redis, setup_postgres};
use crate::middleware::log_suspicious_activity_middleware;


const PATH_STATIC: &str = "/static";
const PATH_ADMIN_STATIC: &str = "/admin/static";
const PATH_ADMIN: &str = "/admin";
const PATH_API_V1: &str = "/api/v1";

fn build_static_dir() -> ServeDir {
    ServeDir::new("static")
        .append_index_html_on_directories(false)
}

fn build_admin_routes() -> Router<AppState> {
    Router::new()
        .route("/logout", get(admin_logout_handler))
        .route("/dashboard", get(admin_dashboard))
        .route("/api/v1/update-submission-status", put(update_admin_status))
        .route("/api/v1/add-submissions", post(create_contact_submission))
        .route("/api/v1/dashboard-page", post(post_admin_dashboard))
        .route("/api/v1/dashboard-stats", get(get_admin_statistics))
        .route("/api/v1/get-submissions-comment", post(get_submission_comments))
        .route("/api/v1/create-submissions-comment", post(crate_submission_comment))
        .route("/api/v1/stats", get(get_admin_stats))
}

fn build_client_routes() -> Router<AppState> {
    Router::new()
        .route("/csrf-token", get(get_csrf_token))
        .route("/contact-submissions", post(accept_form))
        .layer(CookieManagerLayer::new())
        .layer(from_fn(log_suspicious_activity_middleware))
}

fn admin_routes_with_auth(state: AppState) -> Router<AppState> {
    build_admin_routes()
        .route_layer(from_fn_with_state(state, admin_auth_middleware))
}

pub async fn setup_app_state(config: &Config) -> Result<AppState, Box<dyn std::error::Error>> {
    let db_redis = setup_redis(&config.redis_url).await?;
    let db_postgres = setup_postgres(&config.database_url).await?;

    let jwt_secret = config.jwt_secret.clone();
    
    info!("Running database migrations");
    db_postgres.migrate(&config.admin_login, &config.admin_password).await?;
    info!("Database migrations completed");
    
    let shared_state = AppState { 
        db_postgres: Arc::new(db_postgres),
        db_redis: Arc::new(db_redis),
        jwt_secret
    };
    
    Ok(shared_state)
}

pub async fn create_app(config: Config) -> Result<Router, Box<dyn std::error::Error>> {
    let shared_state = setup_app_state(&config).await?;

    let cors = build_cors_layer();
    let static_service = build_static_dir();
    let static_service_admin = build_static_dir();
    let routes = Router::new();

    let client_routes = build_client_routes();

    let app = routes
        .route("/", get(serve_index))
        .route("/privacy-policy", get(polinec_page))
        .route("/admin/api/v1/login", post(admin_login_handler))
        .route("/admin/login", get(admin_login))
        .nest_service(PATH_STATIC, static_service)
        .nest_service(PATH_ADMIN_STATIC, static_service_admin)
        .nest(PATH_ADMIN, admin_routes_with_auth(shared_state.clone()))
        .nest(PATH_API_V1, client_routes)
        .fallback(handle_404);

    let app = apply_common_layers(app, cors).with_state(shared_state);
    
    info!("Server configured successfully");
    Ok(app)
}
