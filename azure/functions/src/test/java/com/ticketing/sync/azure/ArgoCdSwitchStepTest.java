package com.ticketing.sync.azure;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.ticketing.sync.azure.ArgoCdSwitchStep.Action;
import org.junit.jupiter.api.Test;

/** AKS API를 부르는 부분은 실제 클러스터에서만 확인할 수 있다. 여기서는 판단과 JSON 읽기만 본다. */
class ArgoCdSwitchStepTest {

    private static final String STANDBY = "k8s/overlays/aks-standby";
    private static final String ACTIVE = "k8s/overlays/aks";

    private static String application(String path, boolean automated) {
        return """
                {
                  "apiVersion": "argoproj.io/v1alpha1",
                  "kind": "Application",
                  "metadata": {"name": "ticketing", "namespace": "argocd"},
                  "spec": {
                    "project": "default",
                    "source": {"repoURL": "https://github.com/cloud-beyond-space/Ticket.git", "targetRevision": "main", "path": "%s"},
                    "destination": {"server": "https://kubernetes.default.svc", "namespace": "ticketing"},
                    "syncPolicy": {%s"syncOptions": ["CreateNamespace=true"]}
                  }
                }
                """.formatted(path, automated ? "\"automated\": {\"prune\": true, \"selfHeal\": true}, " : "");
    }

    @Test
    void 대기_경로면_바꾸고_이미_활성이면_그대로_둔다() {
        assertEquals(Action.SWITCH, ArgoCdSwitchStep.decide(STANDBY, STANDBY, ACTIVE));
        assertEquals(Action.ALREADY_ACTIVE, ArgoCdSwitchStep.decide(ACTIVE, STANDBY, ACTIVE));
    }

    @Test
    void 대기도_활성도_아닌_경로는_건드리지_않고_실패한다() {
        assertThrows(IllegalStateException.class, () -> ArgoCdSwitchStep.decide("k8s/overlays/eks", STANDBY, ACTIVE));
        assertThrows(IllegalStateException.class, () -> ArgoCdSwitchStep.decide(null, STANDBY, ACTIVE));
    }

    @Test
    void Application_JSON에서_경로와_자동_동기화_여부를_읽는다() {
        assertEquals(STANDBY, ArgoCdSwitchStep.sourcePath(application(STANDBY, true)));
        assertTrue(ArgoCdSwitchStep.automated(application(STANDBY, true)));
        assertFalse(ArgoCdSwitchStep.automated(application(STANDBY, false)));

        assertNull(ArgoCdSwitchStep.sourcePath("{\"spec\":{}}"));
        assertNull(ArgoCdSwitchStep.sourcePath("{}"));
        assertFalse(ArgoCdSwitchStep.automated("{\"spec\":{\"syncPolicy\":{\"automated\":null}}}"));
    }

    @Test
    void patch_본문의_경로는_JSON_문자열로_이스케이프한다() {
        assertEquals("\"k8s/overlays/aks\"", ArgoCdSwitchStep.jsonString(ACTIVE));
        assertEquals("\"a\\\"b\\\\c\"", ArgoCdSwitchStep.jsonString("a\"b\\c"));
    }

    @Test
    void 클러스터_CA가_PEM이_아니면_바로_실패한다() {
        assertThrows(IllegalStateException.class, () -> ArgoCdSwitchStep.clusterCa("bm90IGEgY2VydA=="));
        assertThrows(IllegalStateException.class, () -> ArgoCdSwitchStep.clusterCa(""));
    }
}
