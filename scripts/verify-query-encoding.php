<?php
// Decodes the byte-exact query strings asserted in Tests/MoziaTests/QueryEncodingTests.swift
// with PHP's own parse_str + json_decode (what Laravel's $request->query() and Core's
// RecordQueryParser see) and checks each value arrives exactly as the SDK was given it.
//
//   php scripts/verify-query-encoding.php
$cases = [
    ['where=%7B%22name%22%3A%22a%26b%2Bc%3Dd%22%7D', ['where' => ['name' => 'a&b+c=d']]],
    ['where=%7B%22t%22%3A%22%26%20%3D%20%2B%20%3F%20%23%20%2F%20%25%22%7D', ['where' => ['t' => '& = + ? # / %']]],
    ['where=%7B%22t%22%3A%22a%20b%22%7D', ['where' => ['t' => 'a b']]],
    ['where=%7B%22t%22%3A%22%D9%85%D8%B1%D8%AD%D8%A8%D8%A7%20%C3%A9%22%7D', ['where' => ['t' => 'مرحبا é']]],
    ['where=%7B%22%24or%22%3A%5B%7B%22a%22%3A1%7D%2C%7B%22b%22%3A%7B%22%24gt%22%3A2.5%7D%7D%5D%2C%22c%22%3Anull%2C%22d%22%3Atrue%2C%22e%22%3A%7B%22%24in%22%3A%5B%22x%22%2C%22y%22%5D%7D%7D',
        ['where' => ['$or' => [['a' => 1], ['b' => ['$gt' => 2.5]]], 'c' => null, 'd' => true, 'e' => ['$in' => ['x', 'y']]]]],
    ['where=%7B%22p%22%3A%22%2541%252B%22%7D&cursor=%253D', ['where' => ['p' => '%41%2B'], 'cursor' => '%3D']],
    ['filter%5Bname%5D=x%20y&filter%5Bstatus%5D=a%26b', ['filter' => ['name' => 'x y', 'status' => 'a&b']]],
    ['order=-createdAt%2Ctitle&limit=10&skip=5', ['order' => '-createdAt,title', 'limit' => '10', 'skip' => '5']],
    ['cursor=eyJpZCI6MX0%2B%2F%3D%3D&cursorDirection=before', ['cursor' => 'eyJpZCI6MX0+/==', 'cursorDirection' => 'before']],
    ['includeTotal=false', ['includeTotal' => 'false']],
    ['where=%7B%22n%22%3A1%7D&filter%5Bk%5D=v&order=title&limit=3&skip=0&cursor=c%2B&cursorDirection=after&includeTotal=false',
        ['where' => ['n' => 1], 'filter' => ['k' => 'v'], 'order' => 'title', 'limit' => '3', 'skip' => '0',
         'cursor' => 'c+', 'cursorDirection' => 'after', 'includeTotal' => 'false']],
    // The pre-fix encoding of the first case, for contrast: truncated and mangled.
    ['where=%7B%22name%22:%22a&b+c=d%22%7D&cursor=ab+/==', null],
];
$fail = 0;
foreach ($cases as [$qs, $expected]) {
    parse_str($qs, $got);
    if (isset($got['where'])) {
        $decoded = json_decode($got['where'], true);
        $got['where'] = $decoded ?? ['INVALID JSON' => $got['where']];
    }
    if ($expected === null) {
        echo "pre-fix  " . json_encode($got, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES) . "\n";
        continue;
    }
    $ok = $got == $expected && json_encode($got) === json_encode($expected);
    $fail += $ok ? 0 : 1;
    echo ($ok ? 'ok       ' : 'MISMATCH ') . json_encode($got, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES) . "\n";
}
echo $fail === 0 ? "all " . (count($cases) - 1) . " query strings decode exactly\n" : "$fail mismatches\n";
exit($fail === 0 ? 0 : 1);
