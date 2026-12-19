<?php
/**
 * The rules for copying ONE cloud booking into the hub's MySQL.
 * Returns ['message' => what happened, 'patch' => what to change in the cloud (or null)].
 */

function apply_booking(PDO $pdo, array $cloud, bool $dryRun = false): array
{
    $cloudId = (string) $cloud['id'];
    $label = $cloud['booking_code'] . ' (' . $cloud['booking_date'] . ' ' . substr($cloud['start_time'], 0, 5) . ')';

    $pdo->beginTransaction();
    try {
        $find = $pdo->prepare('SELECT id, status FROM bookings WHERE cloud_booking_id = ? FOR UPDATE');
        $find->execute([$cloudId]);
        $local = $find->fetch(PDO::FETCH_ASSOC);

        $result = $local
            ? update_local($pdo, $cloud, $local, $label)
            : insert_local($pdo, $cloud, $cloudId, $label);

        if ($dryRun) {
            $pdo->rollBack();
            $result['patch'] = null;
        } else {
            $pdo->commit();
        }
        return $result;
    } catch (Throwable $e) {
        if ($pdo->inTransaction()) {
            $pdo->rollBack();
        }
        throw $e;
    }
}

/**
 * Every time a court is busy at the hub, from today on: court number and time only.
 * Online bookings are left out because the cloud already has them.
 */
function local_busy(PDO $pdo, DateTimeImmutable $now): array
{
    $today = $now->format('Y-m-d');

    // 1. Bookings made at the hub or on the hub's own booking page
    $stmt = $pdo->prepare("
        SELECT c.court_number, b.booking_date, b.start_time, b.end_time
        FROM bookings b JOIN courts c ON c.id = b.court_id
        WHERE b.status IN ('confirmed', 'queued') AND b.booking_date >= ?
          AND (b.booking_source <> 'online' OR b.cloud_booking_id IS NULL)");
    $stmt->execute([$today]);
    $busy = $stmt->fetchAll(PDO::FETCH_ASSOC);

    // 2. Players on a court right now (walk-ins)
    $sessions = $pdo->query("
        SELECT c.court_number, s.start_time, s.scheduled_end_time
        FROM court_sessions s JOIN courts c ON c.id = s.court_id
        WHERE s.status = 'active'")->fetchAll(PDO::FETCH_ASSOC);

    foreach ($sessions as $session) {
        $start = new DateTimeImmutable($session['start_time'], $now->getTimezone());
        $end = new DateTimeImmutable($session['scheduled_end_time'], $now->getTimezone());
        if ($end < $now) {
            // Playing overtime, no clear end: keep the court full until the next full hour
            $end = $now->setTime((int) $now->format('H'), 0)->modify('+1 hour');
        }
        $day = max($start->format('Y-m-d'), $today);
        $from = $start->format('Y-m-d') < $day ? '00:00:00' : $start->format('H:i:s');
        $to = $end->format('Y-m-d') > $day ? '23:59:59' : $end->format('H:i:s');
        if ($end->format('Y-m-d') >= $day && $to > $from) {
            $busy[] = ['court_number' => $session['court_number'], 'booking_date' => $day, 'start_time' => $from, 'end_time' => $to];
        }
    }

    return $busy;
}

function result(string $message = '', ?array $patch = null): array
{
    return ['message' => $message, 'patch' => $patch];
}

/** A booking the hub has never seen. */
function insert_local(PDO $pdo, array $cloud, string $cloudId, string $label): array
{
    if ($cloud['status'] !== 'confirmed') {
        return result(); // cancelled before it ever arrived: nothing to do
    }

    // Same court NUMBER on both sides. Lock it, like booking.php does.
    $stmt = $pdo->prepare('SELECT id FROM courts WHERE court_number = ? FOR UPDATE');
    $stmt->execute([(int) $cloud['courts']['court_number']]);
    $courtId = $stmt->fetchColumn();
    if (!$courtId) {
        return result("PROBLEM $label: court number {$cloud['courts']['court_number']} does not exist here.");
    }

    $stmt = $pdo->prepare("
        SELECT booking_code FROM bookings
        WHERE court_id = ? AND booking_date = ? AND status IN ('confirmed', 'queued')
          AND start_time < ? AND end_time > ?
        LIMIT 1");
    $stmt->execute([$courtId, $cloud['booking_date'], $cloud['end_time'], $cloud['start_time']]);
    if ($other = $stmt->fetchColumn()) {
        return result("CONFLICT $label: court already taken by $other. Please call {$cloud['customer_name']} ({$cloud['contact_number']}).");
    }

    $stmt = $pdo->prepare("
        SELECT id FROM court_sessions
        WHERE court_id = ? AND status = 'active' AND start_time < ? AND scheduled_end_time > ?
        LIMIT 1");
    $stmt->execute([
        $courtId,
        $cloud['booking_date'] . ' ' . $cloud['end_time'],
        $cloud['booking_date'] . ' ' . $cloud['start_time'],
    ]);
    if ($stmt->fetchColumn()) {
        return result("CONFLICT $label: a walk-in is playing on that court. Please call {$cloud['customer_name']} ({$cloud['contact_number']}).");
    }

    $stmt = $pdo->prepare("
        INSERT INTO bookings (booking_code, customer_name, contact_number, email, group_size, court_id,
            booking_date, start_time, end_time, duration_hours, status, notes,
            booking_source, cloud_booking_id, last_synced_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'confirmed', ?, 'online', ?, ?)");
    $stmt->execute([
        $cloud['booking_code'], $cloud['customer_name'], $cloud['contact_number'], $cloud['email'],
        (int) $cloud['group_size'], $courtId, $cloud['booking_date'], $cloud['start_time'], $cloud['end_time'],
        $cloud['duration_hours'], $cloud['notes'], $cloudId, date('Y-m-d H:i:s'),
    ]);

    return result("NEW $label: {$cloud['customer_name']}", ['local_id' => (int) $pdo->lastInsertId()]);
}

/** A booking the hub already has: pass changes from one side to the other. */
function update_local(PDO $pdo, array $cloud, array $local, string $label): array
{
    $now = date('Y-m-d H:i:s');

    // Cancelled online (by the customer, or on the online staff page)
    if ($cloud['status'] === 'cancelled') {
        if ($local['status'] === 'confirmed') {
            $stmt = $pdo->prepare("
                UPDATE bookings SET status = 'cancelled', cancelled_at = ?, cancellation_source = ?,
                    cancellation_reason = ?, last_synced_at = ?
                WHERE id = ?");
            $stmt->execute([$now, $cloud['cancellation_source'], $cloud['cancellation_reason'], $now, $local['id']]);
            return result("CANCELLED $label");
        }
        if ($local['status'] === 'queued') {
            return result("PROBLEM $label: cancelled online but the customer is already in the queue.");
        }
        return result();
    }

    // Changed at the hub (arrived, cancelled, no-show...): tell the cloud
    if ($local['status'] !== 'confirmed' && $local['status'] !== $cloud['status']) {
        $patch = ['status' => $local['status'], 'updated_at' => date('c')];
        if ($local['status'] === 'cancelled') {
            $patch['cancelled_at'] = date('c');
            $patch['cancellation_source'] = 'staff';
        }
        return result("SENT $label: now {$local['status']}", $patch);
    }

    return result(); // both sides already agree
}
