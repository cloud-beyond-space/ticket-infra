/* 서버는 이 화면이 붙이는 머리글(X-DRWatch)이 있는 요청만 기록을 바꾸게 해 준다. */
export async function api(path, method = "GET", body) {
  const r = await fetch(path, { method, headers: { "X-DRWatch": "1", "Content-Type": "application/json" },
    body: body ? JSON.stringify(body) : undefined });
  const data = await r.json();
  if (r.status === 401 && path !== "/api/login") window.dispatchEvent(new Event("drwatch-login"));  // 세션이 끝났으면 로그인 화면으로
  if (!r.ok) throw new Error(data.error || "실패");
  return data;
}
