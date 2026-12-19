# Setup sa online booking sa PC sa hub

Sunda ang mga lakang sunod-sunod. Ang mga command i-run sa **PowerShell**.

## Unsa ang kinahanglan

- Windows PC sa hub, nga naa na ang club system sa XAMPP (PHP 8 o mas bag-o)
- Internet (WiFi o mobile data)
- Staff account sa Supabase para **niining hub**

## 1. Ihanda ang cloud (kausa ra matag hub)

Ang demo naay usa ka hub: "Demo Pickleball Hub", Court 1 hangtod 4, ₱100.
Para sa tinuod nga hub, i-run sa **Supabase > SQL Editor**, ug ilisi ang ngalan, ihap sa court, ug presyo:

```sql
-- Ngalan sa hub
update public.hubs set name = 'NGALAN SA HUB', address = 'ADDRESS'
where name = 'Demo Pickleball Hub';

-- Dugang courts (pananglitan hangtod 6), ug presyo
insert into public.courts (hub_id, court_name, court_number, hourly_rate, display_order)
select h.id, 'Court ' || n, n, 100, n
from public.hubs h cross join generate_series(1, 6) as n
where h.name = 'NGALAN SA HUB'
on conflict (hub_id, court_number) do nothing;

update public.courts set hourly_rate = 100;
```

**Importante:** ang `court_number` sa cloud kinahanglan **parehas** sa `court_number` sa imong MySQL `courts` table.

Papasa usab ang mga test booking sa dili pa magsugod:

```sql
delete from public.bookings;
delete from public.waitlist;
delete from public.busy_times;
```

> Ang tulo ka linya sa ibabaw mo-papas gyud. Gamita lang **sa wala pa** magsugod ang tinuod nga customer.

## 2. I-kopya ang folder ngadto sa PC sa hub

Sa GitHub: `ymanej-ux/pickleball-booking` > **Code** > **Download ZIP**. I-extract ngadto sa:

```
C:\pickleball-booking
```

**Ayaw ibutang sa sulod sa `htdocs`**, kay naa kini password.

## 3. Himoa ang `config.php`

```powershell
Copy-Item C:\pickleball-booking\sync\config.example.php C:\pickleball-booking\sync\config.php
```

```powershell
notepad C:\pickleball-booking\sync\config.php
```

Usba:

| Linya | Ibutang |
|---|---|
| `app_path` | folder sa club system, pananglitan `C:/xampp/htdocs/pickleball_club` |
| `email` | staff email sa hub |
| `password` | staff password |

## 4. Backup una

phpMyAdmin > `pickleball_club_db` > **Export** > **Go**. Itagoa ang file.

## 5. Dry run (walay mausab)

Ilisi ang `C:\xampp` kung lahi ang folder sa XAMPP.

```powershell
C:\xampp\php\php.exe C:\pickleball-booking\sync\sync.php --dry-run
```

Dapat mahuman kini nga walay error. Dayon i-run nga tinuod:

```powershell
C:\xampp\php\php.exe C:\pickleball-booking\sync\sync.php
```

## 6. Himoa nga automatic (matag 1 ka minuto)

I-copy ang tibuok block, i-paste sa PowerShell:

```powershell
$action = New-ScheduledTaskAction -Execute "C:\xampp\php\php-win.exe" -Argument '"C:\pickleball-booking\sync\sync.php"'
$trigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName "PickleSync" -Action $action -Trigger $trigger -Settings $settings
```

Susiha (ang `LastTaskResult` dapat `0`):

```powershell
Get-ScheduledTaskInfo -TaskName "PickleSync"
```

## 7. Auto-refresh sa Online Reservations

Kung ang sistema sa hub **wala pa** ang auto-refresh, kinahanglan idugang sa `modules\reservations.php` (i-backup una ang file). Kung wala, mo-abot gihapon ang booking, apan kinahanglan i-F5.

## 8. Test sa dili pa i-anunsyo

- [ ] Book sa phone, mo-gawas sa Online Reservations
- [ ] Cancel sa phone, ma-cancel sa sistema
- [ ] Start og walk-in sa court, **full** sa booking page
- [ ] Tapusa ang session, libre na balik
- [ ] START & ADD TO QUEUE, **QUEUED** sa online staff page

## Kung naay problema

Ablihi ang `C:\pickleball-booking\sync\sync.log`.

| Mensahe | Buhaton |
|---|---|
| `No internet?` | Susiha ang koneksyon. Mo-sync ra inig balik. |
| `invalid_credentials` | Sayop ang email o password sa `config.php` |
| `CONFLICT ... Please call` | Naay naka-una sa court. Tawagi ang customer, dayon i-cancel ang iyang booking sa online staff page. |
| `court number ... does not exist` | Dili parehas ang `court_number` sa cloud ug MySQL |
| Walay bag-o sa log, walay booking | Susiha kung nagdagan ang MySQL ug ang task |

Undangon ang sync:

```powershell
Disable-ScheduledTask -TaskName "PickleSync"
```

## Pahinumdom sa owner

- Naka-on ang PC, naka-login, ug nagdagan ang MySQL samtang open ang hub.
- Ang free nga Supabase mo-pause kung 1 ka semana walay gamit. Para sa tinuod nga negosyo, hunahunaa ang bayad nga plan (naay backup).
- Mo-tipig kini og ngalan ug number sa customer: gamita lang para sa booking.
- Ang naghulat sa queue nga wala pay court **dili** pa mo-block online.
