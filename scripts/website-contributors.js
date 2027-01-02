'use strict';

const { execFileSync } = require('node:child_process');
const owners = ['Banan1cee', 'whalegirl12'];

// REST 的 issues 混合列表可能缺少历史 PR，分别按合并、关闭状态读取并核对总数。
function readPages(owner, kind, state) {
  const query = `query($owner:String!, $endCursor:String) {
    repository(owner:$owner, name:"whale_girl") {
      records:${kind}(first:100, after:$endCursor, states:${state}) {
        totalCount pageInfo { hasNextPage endCursor }
        nodes { number author { __typename login } }
      }
    }
  }`;
  return JSON.parse(execFileSync('gh', ['api', 'graphql', '--paginate', '--slurp',
    '-F', 'owner=' + owner, '-f', 'query=' + query], { encoding: 'utf8', timeout: 90000, maxBuffer: 8388608 }));
}

function contributors(read = readPages) {
  const people = new Map();
  for (const owner of owners) {
    for (const [kind, state] of [['pullRequests', 'MERGED'], ['issues', 'CLOSED']]) {
      const pages = read(owner, kind, state);
      const seen = new Set();
      const total = pages[0]?.data?.repository?.records?.totalCount;
      for (const page of pages) {
        const records = page.data?.repository?.records;
        if (page.errors?.length || !records || records.totalCount !== total) throw new Error('贡献记录分页异常');
        for (const { number, author } of records.nodes) {
          if (!Number.isSafeInteger(number) || seen.has(number)) throw new Error('贡献记录编号异常');
          seen.add(number);
          if (author?.__typename !== 'User') continue;
          const key = author.login.toLowerCase();
          if (!people.has(key)) people.set(key, { login: author.login, pullRequests: 0, issues: 0 });
          people.get(key)[kind]++;
        }
      }
      if (seen.size !== total || pages.at(-1).data.repository.records.pageInfo.hasNextPage) {
        throw new Error('贡献记录不完整');
      }
    }
  }
  return [...people.values()].sort((a, b) => a.login.localeCompare(b.login, 'en'));
}

function communityOnly(people, members) {
  const accounts = new Set(members.flatMap(member => [member.login, ...(member.aliases || [])])
    .map(login => login.toLowerCase()));
  return people.filter(person => !accounts.has(person.login.toLowerCase()));
}

if (require.main === module) {
  const { members } = require('../website/content/team.json');
  console.log(JSON.stringify(communityOnly(contributors(), members), null, 2));
}

module.exports = { contributors, communityOnly };
