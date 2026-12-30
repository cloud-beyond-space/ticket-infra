package com.ticketing.sync.azure;

import com.azure.security.keyvault.secrets.SecretClient;
import com.ticketing.sync.Env;
import com.ticketing.sync.failover.FailoverRunner;
import java.sql.Connection;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.Properties;
import java.util.function.Supplier;
import java.util.logging.Logger;

/**
 * 전환 1단계: Azure MySQL의 data-in 복제를 끊는다(= 승격. 끊으면 읽기 · 쓰기 서버다. 따로 승격하는 동작은 없다).
 * 운영자용 스크립트 core/modules/data/scripts/mysql-replication-stop.sh 와 같은 일을 JDBC로 한다.
 *
 *   SHOW REPLICA STATUS -> CALL mysql.az_replication_stop -> CALL mysql.az_replication_remove_master -> gtid_executed 기록
 *
 * 경로: 함수(func 서브넷, VNet 통합) -> MySQL(위임 서브넷, 사설 IP) 3306/TLS. 같은 VNet이라 VPN을 타지 않는다.
 * 계정: 관리자(mysqladmin). az_replication_* 프로시저는 관리자만 부를 수 있다. 비밀번호는 실행할 때 Key Vault에서 읽는다.
 * 멱등: 복제 설정이 없으면 아무것도 하지 않고 성공한다.
 */
public final class MysqlReplicationStep implements FailoverRunner.Step {

    public static final String NAME = "STOP_REPLICATION";

    private final Supplier<SecretClient> keyVault;

    public MysqlReplicationStep(Supplier<SecretClient> keyVault) {
        this.keyVault = keyVault;
    }

    @Override
    public String name() {
        return NAME;
    }

    @Override
    public String run(Logger log) throws SQLException {
        try (Connection connection = connect(); Statement statement = connection.createStatement()) {
            String before = replicaStatus(statement);
            if (before == null) {
                log.info(() -> "복제 설정이 없다(이미 끊겼다)");
                return "복제 설정 없음(이미 끊김). gtid_executed=" + gtidExecuted(statement);
            }
            log.info(() -> "끊기 전 복제 상태: " + before);

            statement.execute("CALL mysql.az_replication_stop");
            statement.execute("CALL mysql.az_replication_remove_master");

            String after = replicaStatus(statement);
            if (after != null) {
                throw new IllegalStateException("복제를 끊었는데 SHOW REPLICA STATUS 가 남아 있다: " + after);
            }
            // 복귀(failback) 때 RDS를 어디서부터 따라오게 할지 정하는 기준이다
            return "복제 해제. 직전 상태 " + before + ". gtid_executed=" + gtidExecuted(statement);
        }
    }

    @Override
    public String describe(Logger log) throws SQLException {
        try (Connection connection = connect(); Statement statement = connection.createStatement()) {
            String status = replicaStatus(statement);
            return status == null
                    ? "복제 설정 없음. 실행해도 바꾸는 것이 없다"
                    : "az_replication_stop · az_replication_remove_master 를 부른다. 현재 " + status;
        }
    }

    /** 요약 한 줄. 복제 설정이 없으면 null. */
    private static String replicaStatus(Statement statement) throws SQLException {
        try (ResultSet result = statement.executeQuery("SHOW REPLICA STATUS")) {
            if (!result.next()) {
                return null;
            }
            return "Source_Host=" + result.getString("Source_Host")
                    + " IO=" + result.getString("Replica_IO_Running")
                    + " SQL=" + result.getString("Replica_SQL_Running")
                    // 원본에 닿지 않으면 NULL 이다. 실제 장애에서는 대개 NULL 이고, 마지막 복제 시점 이후의 데이터는 없다
                    + " Seconds_Behind_Source=" + result.getString("Seconds_Behind_Source");
        }
    }

    private static String gtidExecuted(Statement statement) throws SQLException {
        try (ResultSet result = statement.executeQuery("SELECT @@GLOBAL.gtid_executed")) {
            result.next();
            String value = result.getString(1);
            return value == null ? "" : value.replaceAll("\\s+", "");
        }
    }

    private Connection connect() throws SQLException {
        String host = Env.required("MYSQL_HOST");
        String secretName = Env.optional("MYSQL_ADMIN_PASSWORD_SECRET", "mysql-admin-password");

        Properties properties = new Properties();
        properties.setProperty("user", Env.optional("MYSQL_ADMIN_USER", "mysqladmin"));
        properties.setProperty("password", keyVault.get().getSecret(secretName).getValue());
        // Azure MySQL은 TLS 접속만 받는다(require_secure_transport = ON). 스크립트 · 앱(DB_SSL_MODE)과 같은 기본값
        properties.setProperty("sslMode", Env.optional("MYSQL_SSL_MODE", "REQUIRED"));
        properties.setProperty("connectTimeout", "10000");
        properties.setProperty("socketTimeout", "60000");

        // DriverManager는 함수 워커의 클래스 로더에서 드라이버를 못 찾을 수 있어 직접 만든다
        Connection connection = new com.mysql.cj.jdbc.Driver().connect("jdbc:mysql://" + host + ":3306/", properties);
        if (connection == null) {
            throw new SQLException("MySQL 접속 URL을 드라이버가 받지 않았다");
        }
        return connection;
    }
}
