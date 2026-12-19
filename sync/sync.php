<?php
/**
 * Copies online bookings from the cloud into the hub's MySQL. Runs on the hub PC only.
 *
 *   php sync.php --dry-run    shows what WOULD happen, changes nothing
 *   php sync.php              does it
 */

if (PHP_SAPI !== 'cli') {
    http_response_code(403);
    exit;
}

$dryRun = in_array('--dry-run', $argv, true);

if (!is_file(__DIR__ . '/config.php')) {
    exit("Missing config.php. Copy config.example.php to config.php and fill it in.\n");
}
$config = require __DIR__ . '/config.php';

// Only one run at a time (the scheduler starts it every minute)
$lock = fopen(__DIR__ . '/sync.lock', 'c');
if (!flock($lock, LOCK_EX | LOCK_NB)) {
    exit;
}

// Reuse the club system's own database connection: this gives us $pdo
require rtrim($config['app_path'], '/\\') . '/config/database.php';
require __DIR__ . '/lib.php';
date_default_timezone_set('Asia/Manila');

function say(string $message): void
{
    $line = date('Y-m-d H:i:s') . '  ' . $message . "\n";
    echo $line;
    file_put_contents(__DIR__ . '/sync.log', $line, FILE_APPEND);
}

function cloud(array $config, string $method, string $path, ?array $body = null, ?string $token = null): mixed // a list of rows, or a number (set_busy_times)
{
    $headers = ['apikey: ' . $config['key'], 'Content-Type: application/json', 'Prefer: return=minimal'];
    if ($token) {
        $headers[] = 'Authorization: Bearer ' . $token;
    }
    $curl = curl_init($config['url'] . $path);
    curl_setopt_array($curl, [
        CURLOPT_CUSTOMREQUEST => $method,
        CURLOPT_HTTPHEADER => $headers,
        CURLOPT_RETURNTRANSFER => true,
        CURLOPT_TIMEOUT => 30,
    ]);
    if ($body !== null) {
        curl_setopt($curl, CURLOPT_POSTFIELDS, json_encode($body));
    }
    $response = curl_exec($curl);
    if ($response === false) {
        throw new RuntimeException('No internet? ' . curl_error($curl));
    }
    $status = curl_getinfo($curl, CURLINFO_HTTP_CODE);
    if ($status >= 300) {
        throw new RuntimeException("The cloud said no (HTTP $status): $response");
    }
    return $response === '' ? [] : json_decode($response, true, 32, JSON_THROW_ON_ERROR);
}

try {
    // Sign in as the hub's staff account: the cloud only shows this hub's bookings
    $token = cloud($config, 'POST', '/auth/v1/token?grant_type=password', [
        'email' => $config['email'],
        'password' => $config['password'],
    ])['access_token'];

    $since = date('Y-m-d', strtotime('-1 day'));
    $rows = cloud($config, 'GET', '/rest/v1/bookings?select=*,courts(court_number)'
        . "&booking_source=eq.online&booking_date=gte.$since&order=id", null, $token);
} catch (Throwable $e) {
    say($e->getMessage());
    exit(1);
}

foreach ($rows as $row) {
    try {
        $result = apply_booking($pdo, $row, $dryRun);
        if ($result['message'] !== '') {
            say(($dryRun ? '[dry run] ' : '') . $result['message']);
        }
        if ($result['patch']) {
            cloud($config, 'PATCH', '/rest/v1/bookings?id=eq.' . (int) $row['id'], $result['patch'], $token);
        }
    } catch (Throwable $e) {
        say('ERROR ' . $row['booking_code'] . ': ' . $e->getMessage()); // one bad row must not stop the rest
    }
}

// The other direction: tell the cloud which times are busy at the hub
try {
    $busy = local_busy($pdo, new DateTimeImmutable('now'));
    if ($dryRun) {
        echo '[dry run] ' . count($busy) . " busy time(s) would be uploaded.\n";
    } else {
        cloud($config, 'POST', '/rest/v1/rpc/set_busy_times', ['p_rows' => $busy], $token);
    }
} catch (Throwable $e) {
    say('ERROR uploading busy times: ' . $e->getMessage());
}

if ($dryRun) {
    echo 'Checked ' . count($rows) . " online booking(s). Nothing was changed.\n";
}
