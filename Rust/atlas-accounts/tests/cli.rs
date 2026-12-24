use std::process::Command;

#[test]
fn example_configs_load_without_connecting_to_services() {
    use atlas_accounts::{auth::DataServicesConfig, google_oidc, public_accounts};

    // The real loaders require owner-only regular files at absolute paths.
    let directory = tempfile::tempdir().unwrap();
    let copy = |name: &str| {
        let path = directory.path().join(name);
        let example = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("examples")
            .join(format!("{name}.example"));
        std::fs::copy(example, &path).unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        }
        path
    };
    public_accounts::Config::from_file(&copy("accounts.json")).unwrap();
    google_oidc::Config::from_file(&copy("google-oauth.json")).unwrap();
    for file in ["runtime.json", "operator.json", "test-runtime.json"] {
        let data = DataServicesConfig::from_file(&copy(file)).unwrap();
        data.postgres_url.parse::<postgres::Config>().unwrap();
        redis::Client::open(data.redis_url.as_str()).unwrap();
        if file == "test-runtime.json" {
            assert!(
                url::Url::parse(&data.postgres_url)
                    .unwrap()
                    .path()
                    .starts_with("/ctos_test_")
            );
            assert_eq!(url::Url::parse(&data.redis_url).unwrap().path(), "/15");
        }
    }
}

#[test]
fn operator_mode_is_never_implicit() {
    let output = Command::new(env!("CARGO_BIN_EXE_atlas-accounts"))
        .args(["--config", "unused.json"])
        .output()
        .unwrap();
    assert!(!output.status.success());
    let help = String::from_utf8(output.stderr).unwrap();
    assert!(help.contains("accounts") && help.contains("init"));
}

#[test]
fn invalid_configs_fail_before_binding_or_migration_and_never_echo_values() {
    let directory = tempfile::tempdir().unwrap();
    let path = directory.path().join("invalid.json");
    std::fs::write(&path, r#"{"unexpected":"synthetic-confidential-marker"}"#).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
    }
    for mode in ["accounts", "init"] {
        let output = Command::new(env!("CARGO_BIN_EXE_atlas-accounts"))
            .arg("--config")
            .arg(&path)
            .arg(mode)
            .output()
            .unwrap();
        assert!(!output.status.success());
        assert!(output.stdout.is_empty());
        let error = String::from_utf8(output.stderr).unwrap();
        assert!(error.contains("configuration"));
        assert!(!error.contains("synthetic-confidential-marker"));
    }
}
