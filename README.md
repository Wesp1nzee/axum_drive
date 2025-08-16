# Axiom Drive

**Axiom Drive** is a Rust web application built with the [Axum](https://crates.io/crates/axum) framework. It provides a RESTful API backed by PostgreSQL (via `sqlx`) and Redis.

---

## Table of Contents

- [Features](#features)  
- [Requirements](#requirements)  
- [Installation](#installation)  
- [Database & Migrations](#database--migrations)  
- [Running the Application](#running-the-application)  
- [Project Structure](#project-structure)  
- [License](#license)

---

## Features

- HTTP server built with [Axum](https://crates.io/crates/axum)  
- Asynchronous runtime powered by [Tokio](https://crates.io/crates/tokio)  
- Layered middleware using [Tower](https://crates.io/crates/tower) & [Tower HTTP](https://crates.io/crates/tower-http)  
- CORS support, GZIP compression, and request timeouts  
- Structured logging and tracing with `tracing` & `tracing-subscriber`  
- PostgreSQL integration via [SQLx](https://crates.io/crates/sqlx) (with migrations and compile-time checked queries)  
- Caching & Pub/Sub using Redis (`redis` crate)  
- Configuration management with `.env` files (`dotenvy`)  
- Password hashing via `bcrypt`  
- UUIDs & date-time handling with `uuid` & `chrono`  
- JSON serialization with `serde` & `serde_json`

---

## Requirements

- Rust **1.70** or higher  
- PostgreSQL **12** or higher  
- Redis **6** or higher  
- Optional: `cargo-make` for task automation

---

## Installation

1. Clone the repository:
   ```bash
   git clone https://github.com/Wesp1nzee/expertiza.git
   cd expertiza


2. Download dependencies:

   ```bash
   cargo fetch
   ```

---

## Database & Migrations

Migrations are stored in the `migrations/` directory. To apply migrations:

```bash
# Create a new migration (optional):
cargo sqlx migrate add create_users_table

# Run all pending migrations:
cargo sqlx migrate run
```

> Note: SQLx requires `DATABASE_URL` to be set in the environment to run migrations.

---

## Running the Application

```bash
# Development mode with auto-reload (requires cargo-watch):
cargo install cargo-watch
cargo watch -x run

# Or simply:
cargo run
```

The server will start on `127.0.0.1:3000` by default.

---

## Project Structure

```
├── Cargo.toml             # Cargo manifest
├── migrations/            # SQL migrations
├── src/
│   ├── main.rs            # Application entry point
│   ├── routes/            # API route definitions
│   ├── handlers/          # Request handlers
│   ├── models/            # Data models & entities
│   ├── db/                # Database setup & repositories
│   └── utils/             # Utility modules
├── static/                # Static assets (CSS, JS, images)
└── templates/             # HTML templates (if used)
```
---

## License

MIT © 2025 Wesp1nzee

---
