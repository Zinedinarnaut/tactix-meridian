use atlas_accounts::{
    auth::DataServicesConfig,
    browser_sync,
    error::{Error, Result},
    public_accounts,
};
use clap::{Parser, Subcommand};
use std::{path::PathBuf, process::ExitCode, time::Duration};

#[derive(Parser)]
#[command(version, about)]
struct Cli {
    /// Absolute path to an owner-only JSON file. See the command help for its format.
    #[arg(long)]
    config: PathBuf,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Serve Meridian on loopback. --config points to the accounts listener configuration.
    Accounts,
    /// Provision PostgreSQL. --config points to an operator data-services configuration.
    Init {
        /// Also provision browser sync and profile media using this existing key file.
        #[arg(long)]
        sync_key: Option<PathBuf>,
    },
}

const INIT_ERROR: Error = Error::Invalid(
    "Could not initialize the account schema. Check PostgreSQL and the operator role.",
);

async fn run(cli: Cli) -> Result<()> {
    match cli.command {
        Command::Accounts => {
            public_accounts::serve(public_accounts::Config::from_file(&cli.config)?).await
        }
        Command::Init { sync_key } => {
            let data = DataServicesConfig::from_file(&cli.config)?;
            let mut config: postgres::Config = data.postgres_url.parse().map_err(|_| INIT_ERROR)?;
            config.connect_timeout(Duration::from_secs(5));
            config.options("-c statement_timeout=30000 -c lock_timeout=5000");
            tokio::task::spawn_blocking(move || {
                let mut client = config.connect(postgres::NoTls).map_err(|_| INIT_ERROR)?;
                let mut tx = client.transaction().map_err(|_| INIT_ERROR)?;
                tx.batch_execute(include_str!("auth_schema.sql"))
                    .map_err(|_| INIT_ERROR)?;
                tx.batch_execute(include_str!("google_oidc_schema.sql"))
                    .map_err(|_| INIT_ERROR)?;
                tx.batch_execute(include_str!("passkey_schema.sql"))
                    .map_err(|_| INIT_ERROR)?;
                tx.commit().map_err(|_| INIT_ERROR)
            })
            .await
            .map_err(|_| INIT_ERROR)??;
            if let Some(key_path) = sync_key {
                browser_sync::initialize_schema(&data.postgres_url, &key_path).await?;
            }
            Ok(())
        }
    }
}

#[tokio::main]
async fn main() -> ExitCode {
    match run(Cli::parse()).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("Meridian accounts could not start. {error}");
            ExitCode::FAILURE
        }
    }
}
