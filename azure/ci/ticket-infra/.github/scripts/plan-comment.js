// terraform plan 출력을 잡 요약(Job Summary)과 PR 댓글에 남긴다
//   PLAN_NAME: 제목에 넣을 이름(shared · dev · bootstrap-argocd dev …), PLAN_FILE: plan 출력 파일
// 같은 제목의 댓글이 있으면 새로 달지 않고 고친다
const fs = require('fs');

module.exports = async ({ github, context, core }) => {
  const title = `#### Terraform Plan (${process.env.PLAN_NAME})`;
  const file = process.env.PLAN_FILE;

  let plan = fs.existsSync(file) ? fs.readFileSync(file, 'utf8') : '(plan 출력이 없다)';

  // 한 줄 요약: "Plan: 3 to add, …" · "No changes." · 첫 번째 오류
  const summary = (plan.match(/^(Plan: .*|No changes\..*|Error: .*)$/m) || ['(요약 줄 없음)'])[0];

  // PR 댓글은 65,536자까지다. 길면 결과가 있는 뒷부분을 남긴다
  const limit = 60000;
  if (plan.length > limit) {
    plan = `… 앞부분 ${plan.length - limit}자 생략 (전체는 잡 로그) …\n${plan.slice(-limit)}`;
  }

  const body = [
    title,
    '',
    `**${summary}**`,
    '',
    '<details><summary>전체 출력</summary>',
    '',
    '```',
    plan,
    '```',
    '',
    '</details>',
    '',
    `*${context.actor} · run ${context.runId}*`,
  ].join('\n');

  await core.summary.addRaw(body, true).write();

  // workflow_dispatch처럼 PR이 없는 실행은 요약만 남긴다
  if (!context.issue.number) return;

  const comments = await github.paginate(github.rest.issues.listComments, {
    owner: context.repo.owner,
    repo: context.repo.repo,
    issue_number: context.issue.number,
  });
  const previous = comments.find(c => c.user.type === 'Bot' && c.body.startsWith(title));

  if (previous) {
    await github.rest.issues.updateComment({
      owner: context.repo.owner,
      repo: context.repo.repo,
      comment_id: previous.id,
      body,
    });
  } else {
    await github.rest.issues.createComment({
      owner: context.repo.owner,
      repo: context.repo.repo,
      issue_number: context.issue.number,
      body,
    });
  }
};
