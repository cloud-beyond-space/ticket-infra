package com.ticketing.sync.failover;

import java.net.URI;
import java.time.Clock;
import java.util.Map;
import java.util.logging.Logger;

/**
 * SNS HTTPS 요청 한 건의 처리 순서. 함수 진입점(FailoverFunction)은 본문을 넘기고 응답만 돌려준다.
 *
 *   본문 파싱 -> 토픽 허용 목록 -> 서명 검증 -> 종류별 처리
 *     SubscriptionConfirmation : 허용한 토픽이면 SubscribeURL 을 불러 구독을 확정한다
 *     Notification             : ALARM 이면 전환(dry-run 이면 계획만 기록)
 *     그 밖                     : 기록만 하고 200
 *
 * 응답 코드는 SNS 재시도 규칙에 맞춘다: 2xx = 끝, 4xx = 다시 보내지 않음, 5xx = 다시 보냄.
 */
public final class FailoverHandler {

    public record Response(int status, String body) {
    }

    /** 구독 확정(SubscribeURL GET). 실패하면 예외. */
    public interface SubscriptionConfirmer {
        void confirm(URI subscribeUrl);
    }

    private final SnsSignatureVerifier verifier;
    private final AlarmFilter filter;
    private final FailoverRunner runner;
    private final SubscriptionConfirmer confirmer;
    private final boolean dryRun;
    private final Clock clock;

    public FailoverHandler(SnsSignatureVerifier verifier, AlarmFilter filter, FailoverRunner runner,
            SubscriptionConfirmer confirmer, boolean dryRun, Clock clock) {
        this.verifier = verifier;
        this.filter = filter;
        this.runner = runner;
        this.confirmer = confirmer;
        this.dryRun = dryRun;
        this.clock = clock;
    }

    public Response handle(String body, String runId, Logger log) {
        SnsMessage message;
        try {
            message = SnsMessage.parse(body);
        } catch (IllegalArgumentException e) {
            log.warning(() -> "거부(SNS 본문 아님): " + e.getMessage());
            return new Response(400, "bad request");
        }

        // 서명 검증보다 먼저 본다. 모르는 토픽의 인증서를 내려받지 않는다
        if (!filter.topicAllowed(message.topicArn())) {
            log.warning(() -> "거부(허용하지 않은 토픽): " + message);
            return new Response(403, "forbidden");
        }
        try {
            verifier.verify(message);
        } catch (SnsSignatureVerifier.InvalidSignatureException e) {
            log.warning(() -> "거부(서명 검증 실패): " + e.getMessage() + " " + message);
            return new Response(403, "forbidden");
        }

        if (message.isSubscriptionConfirmation()) {
            URI url;
            try {
                url = SnsSignatureVerifier.requireSnsUrl(message.subscribeUrl(), message.topicRegion(), "SubscribeURL");
            } catch (SnsSignatureVerifier.InvalidSignatureException e) {
                log.warning(() -> "거부(SubscribeURL): " + e.getMessage() + " " + message);
                return new Response(403, "forbidden");
            }
            // 구독 확정은 dry-run 과 무관하다. 확정해야 dry-run 알림도 받을 수 있다
            confirmer.confirm(url);
            log.info(() -> "구독을 확정했다: " + message);
            return new Response(200, "subscription confirmed");
        }
        if (!message.isNotification()) {
            log.info(() -> "건너뜀(알림 아님): " + message);
            return new Response(200, "ignored: " + message.type());
        }

        AlarmFilter.Result decision = filter.evaluate(message, clock.instant());
        if (!decision.failover()) {
            log.info(() -> "건너뜀(" + decision.decision() + "): " + decision.reason() + " " + message);
            return new Response(200, "ignored: " + decision.decision());
        }

        if (dryRun) {
            log.info(() -> "[dry-run] 전환 조건 충족: " + decision.reason() + " " + message);
            FailoverRunner.Report report = runner.dryRun(log);
            return new Response(200, text(report));
        }

        log.warning(() -> "장애 전환 시작: " + decision.reason() + " " + message);
        FailoverRunner.Report report;
        try {
            report = runner.run(decision.alarm(), message.messageId(), runId, log);
        } catch (FailoverRunner.StepFailedException e) {
            Throwable cause = e.getCause() == null ? e : e.getCause();
            log.severe(() -> e.getMessage() + " <- " + FailoverRunner.summary(cause));
            // 5xx: SNS가 전달 정책에 따라 다시 보낸다. 다음 호출이 실패한 단계부터 잇는다
            return new Response(500, e.getMessage());
        }
        // 다른 호출이 실행 중이면 503으로 답해 SNS가 나중에 다시 보내게 한다
        // (SNS는 15초 안에 응답이 없으면 실패로 본다. 먼저 온 호출이 응답 없이 죽어도 다음 재시도가 이어받는다)
        int status = report.outcome() == FailoverRunner.Outcome.IN_PROGRESS_ELSEWHERE ? 503 : 200;
        return new Response(status, text(report));
    }

    private static String text(FailoverRunner.Report report) {
        StringBuilder builder = new StringBuilder(report.outcome().name());
        for (Map.Entry<String, String> step : report.steps().entrySet()) {
            builder.append('\n').append(step.getKey()).append(": ").append(step.getValue());
        }
        return builder.toString();
    }
}
