(:
========================================================================
LICENSE AGREEMENT:
This software is distributed WITHOUT ANY WARRANTY and without even the
implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. 
========================================================================
This copy of Docman (a Document managgement an accounting system) 
is licensed under the Server Side Public License (SSPL), v 1 ("the License").

See the License for details about distribution rights, 
modification and transformation of it.

========================================================================
All rights reserved by bintellix GmbH, Germany
========================================================================
@Author: Eduard Huber
@Version: 1.0
======================================================================== 
:)
 
xquery version "3.1";

(: 
/rest/db/apps/docman/modules/module_banking.xqm
:)

module namespace banking = "http://bintellix.com/docman/banking";

import module namespace csv="http://bintellix.com/docman/csv" at "/db/apps/docman/modules/module_csv.xqm";
import module namespace hbci4java="http://exist-db.org/library/hbci4java" at "java:hbci4java.existdb.OnlineBankingModule";
import module namespace xfo="http://bintellix.com/docman/xslfo" at "/db/apps/docman/modules/module_xfo.xqm";
import module namespace document="http://bintellix.com/docman/document" at "/db/apps/docman/modules/module_document.xqm";
import module namespace account="http://bintellix.com/docman/account" at "/db/apps/docman/modules/module_account.xqm";
import module namespace main="http://bintellix.com/docman/main" at "/db/apps/docman/modules/module_main.xqm";

declare namespace docman = "http://docman.bintellix.com";

declare variable $banking:match-days-before as xs:integer := 14;
declare variable $banking:match-days-after as xs:integer := 21;

(: declare decimal-format local:EU decimal-separator = "," grouping-separator = "."; :)

(: Filename-safe token for passport paths. :)
declare function banking:passport-token($value as xs:string?) as xs:string {
	let $raw := normalize-space(string($value))
	let $safe := replace($raw, '[^A-Za-z0-9._-]', '_')
	return if ($safe != '') then $safe else 'unknown'
};

(: Persistent passport path: absolute Passport/@url or EXIST_HOME/docman-passports.
   Shared per bank login: passport_{BLZ}_{UserID}.dat (not per Unterkonto/@kto).
   Relative placeholders and /tmp/passport*.dat are ignored. :)
declare function banking:passport-path($bank as element(BankAccount)?, $account-id as xs:string) as xs:string {
	let $online := $bank/BankAccountDetail/OnlineBanking
	let $configured := normalize-space(string(($online/Passport/@url)[1]))
	let $blz := banking:passport-token((
		$bank/BankAccountDetail/BLZ[normalize-space(.) != ''],
		$online/Hostname[normalize-space(.) != '']
	)[1])
	let $user-id := banking:passport-token((
		$online/Auth/UserID[normalize-space(.) != ''],
		$online/Auth/BankUserID[normalize-space(.) != ''],
		$account-id
	)[1])
	let $default := system:get-exist-home() || '/docman-passports/passport_' || $blz || '_' || $user-id || '.dat'
	(: /tmp/passport*.dat is a legacy placeholder, not a stable store. :)
	let $legacy-tmp := matches($configured, '^/tmp/passport.*\.dat$')
	let $absolute :=
		not($legacy-tmp)
		and (
			starts-with($configured, '/')
			or matches($configured, '^[A-Za-z]:[/\\]')
			or starts-with($configured, 'file:')
		)
	return
		if ($configured != '' and $absolute) then
			if (starts-with($configured, 'file:')) then
				substring-after($configured, 'file:')
			else
				$configured
		else
			$default
};

declare function banking:as-string($value) as xs:string {
	string-join($value ! string(.), '')
};

(: FinTS-Host: Schema strippen, Pfad behalten. "https://fints.dkb.de/fints" → "fints.dkb.de/fints" :)
declare function banking:normalize-fints-host($raw as xs:string?) as xs:string {
	let $s := normalize-space(string(($raw, "")[1]))
	return replace($s, "^https?://", "", "i")
};

(: Loaded hbci4java XAR version (empty if module missing). :)
declare function banking:hbci-module-version() as xs:string {
	let $fn := function-lookup(xs:QName("hbci4java:version"), 0)
	return
		if (exists($fn)) then banking:as-string($fn())
		else ""
};

(: OnlineBanking aktiv? @enabled="false" pausiert FinTS; fehlend/true = an (wenn Inhalt da). :)
declare function banking:online-enabled($bank as element(BankAccount)?) as xs:boolean {
	let $online := $bank/BankAccountDetail/OnlineBanking
	return
		exists($online/(Auth|Hostname|AccountNumber|MessageIn|MessageOut|Passport|Procedures|Parameters))
		and not(string($online/@enabled) = 'false')
};

declare function banking:require-online-enabled($bank as element(BankAccount)?) {
	if (banking:online-enabled($bank)) then ()
	else
		error(
			xs:QName('docman:OnlineBankingDisabled'),
			'Online-Banking ist für dieses Konto deaktiviert (OnlineBanking/@enabled=false).'
		)
};

(: FinTS-Kontonummer: Pflicht-String OnlineBanking/AccountNumber, kein Fallback auf KTNR/@kto. :)
declare function banking:fints-account-number($bank as element(BankAccount)?) as xs:string {
	let $acc := normalize-space(string($bank/BankAccountDetail/OnlineBanking/AccountNumber))
	return
		if ($acc = '') then
			error(xs:QName('docman:MissingAccountNumber'), 'OnlineBanking/AccountNumber is required (exact FinTS account number string).')
		else
			$acc
};

(: Highlevel-Jobnamen (hbci4java) ↔ Lowlevel-Segmente (HK*). :)
declare function banking:procedure-aliases($code as xs:string) as xs:string+ {
	let $c := $code
	return
		if ($c = ("HKCCS", "UebSEPA")) then ("HKCCS", "UebSEPA")
		else if ($c = ("HKDSE", "LastSEPA")) then ("HKDSE", "LastSEPA")
		else if ($c = ("HKCUM", "UmbSEPA")) then ("HKCUM", "UmbSEPA")
		else if ($c = ("HKKAZ", "KUmsZeit", "KUmsAll", "KUmsZeitCamt", "HKCAZ")) then ("HKKAZ", "HKCAZ", "KUmsZeit", "KUmsAll", "KUmsZeitCamt")
		else if ($c = ("HKDSN", "LastB2BSEPA")) then ("HKDSN", "LastB2BSEPA")
		else if ($c = ("HKCCM", "SammelUebSEPA")) then ("HKCCM", "SammelUebSEPA")
		else if ($c = ("HKCSE", "SammelLastSEPA")) then ("HKCSE", "SammelLastSEPA")
		else if ($c = ("HKSAL", "Saldo", "SaldoReq")) then ("HKSAL", "Saldo", "SaldoReq")
		else if ($c = ("HKIPP", "HKTAN", "TAN2Step")) then ("HKIPP", "HKTAN", "TAN2Step")
		else if ($c = ("HKSPA", "SEPAInfo")) then ("HKSPA", "SEPAInfo")
		else $c
};

(: Geschäftsvorfall in der Bankverbindung freigeschaltet? :)
declare function banking:procedure-enabled($bank as element(BankAccount)?, $code as xs:string) as xs:boolean {
	let $wanted :=
		for $alias in banking:procedure-aliases($code)
		return upper-case($alias)
	return
		exists($bank/BankAccountDetail/OnlineBanking/Procedures/Procedure[
			upper-case(@code) = $wanted
			and (@enabled = 'true' or @enabled = '1')
		])
};

declare function banking:require-procedure($bank as element(BankAccount)?, $code as xs:string, $label as xs:string) {
	if (banking:procedure-enabled($bank, $code)) then
		()
	else
		error(
			xs:QName('docman:ProcedureDisabled'),
			concat($label, ' (', $code, ') ist für dieses Konto nicht freigeschaltet. In der Bankverbindung unter Geschäftsvorfälle aktivieren.')
		)
};

declare function banking:passport-secret($bank as element(BankAccount)?) as xs:string {
	let $configured := normalize-space(string($bank/BankAccountDetail/OnlineBanking/Parameters/Parameter[@name='passportSecret']))
	return
		if ($configured != '') then $configured else 'geheim'
};

(:
	hbci4java:initialize is arity 17 in 0.6 (passport+mode) and arity 15 in older jars still loaded in JVM.
	Use function-lookup so module_banking compiles against either build.
:)
declare function banking:hbci-initialize(
	$account-key as xs:string,
	$port,
	$blz,
	$bic,
	$iban,
	$ktnr,
	$bank-user-id,
	$customer-id,
	$secret as xs:string,
	$auth-type,
	$pin,
	$message-in-url,
	$message-out-url,
	$auth-header as xs:string,
	$passport as xs:string,
	$mode as xs:string
) {
	let $init17 := function-lookup(xs:QName("hbci4java:initialize"), 17)
	let $init15 := function-lookup(xs:QName("hbci4java:initialize"), 15)
	return
		if (exists($init17)) then
			$init17($account-key, "DE", $port, $blz, $bic, $iban, $ktnr, $bank-user-id, $customer-id, $secret, $auth-type, $pin, $message-in-url, $message-out-url, $auth-header, $passport, $mode)
		else if (exists($init15)) then
			$init15($account-key, "DE", $port, $blz, $bic, $iban, $ktnr, $bank-user-id, $customer-id, $secret, $auth-type, $pin, $message-in-url, $message-out-url, $auth-header)
		else
			error(xs:QName("docman:HbciMissing"), "hbci4java:initialize is not available (expected arity 17 or 15)")
};

(:
	arangeDirectDebit / arangeInternalTransfer fehlen in älteren hbci4java-XARs (z. B. 0.6).
	Statische Aufrufe verhindern dann das Laden von module_banking und damit restxq-bank (HTTP 405).
:)
declare function banking:hbci-arange-bank-transfer(
	$account-key as xs:string,
	$country as xs:string, $bic as xs:string, $iban as xs:string, $name as xs:string,
	$date as xs:date, $amount as xs:double, $currency as xs:string, $usage as xs:string
) {
	let $fn := function-lookup(xs:QName("hbci4java:arangeBankTransfer"), 9)
	return
		if (exists($fn)) then
			$fn($account-key, $country, $bic, $iban, $name, $date, $amount, $currency, $usage)
		else
			error(xs:QName("docman:HbciMissing"), "hbci4java:arangeBankTransfer is not available")
};

declare function banking:hbci-arange-direct-debit(
	$account-key as xs:string,
	$country as xs:string, $bic as xs:string, $iban as xs:string, $name as xs:string,
	$date as xs:date, $amount as xs:double, $currency as xs:string, $usage as xs:string,
	$mandate-id as xs:string, $mandate-date as xs:date, $creditor-id as xs:string
) {
	let $fn := function-lookup(xs:QName("hbci4java:arangeDirectDebit"), 12)
	return
		if (exists($fn)) then
			$fn($account-key, $country, $bic, $iban, $name, $date, $amount, $currency, $usage, $mandate-id, $mandate-date, $creditor-id)
		else
			error(xs:QName("docman:HbciMissing"), "hbci4java:arangeDirectDebit is not available (XAR mit Lastschrift-Support noetig)")
};

declare function banking:hbci-arange-internal-transfer(
	$account-key as xs:string,
	$country as xs:string, $bic as xs:string, $iban as xs:string, $name as xs:string,
	$date as xs:date, $amount as xs:double, $currency as xs:string, $usage as xs:string
) {
	let $fn := function-lookup(xs:QName("hbci4java:arangeInternalTransfer"), 9)
	return
		if (exists($fn)) then
			$fn($account-key, $country, $bic, $iban, $name, $date, $amount, $currency, $usage)
		else
			error(xs:QName("docman:HbciMissing"), "hbci4java:arangeInternalTransfer is not available (XAR mit HKCUM-Support noetig)")
};

(: FinTS setup probe: one login, structured diagnosis. $pin-override empty → use stored PIN. :)
declare function banking:fints-probe(
	$home-data as xs:string,
	$tenant as xs:string,
	$bank-account as xs:string,
	$year as xs:integer,
	$pin-override as xs:string?
) as item()* {
	banking:fints-probe($home-data, $tenant, $bank-account, $year, $pin-override, ())
};

declare function banking:fints-probe(
	$home-data as xs:string,
	$tenant as xs:string,
	$bank-account as xs:string,
	$year as xs:integer,
	$pin-override as xs:string?,
	$auth-type-override as xs:string?
) {
	let $bank := (collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account])[1]
	let $detail := $bank/BankAccountDetail
	let $online := $detail/OnlineBanking
	let $bank-user-id := banking:as-string((
		$online/Auth/UserID[normalize-space(.) != ''],
		$online/Auth/BankUserID[normalize-space(.) != ''],
		$detail/BankUserID[normalize-space(.) != ''],
		$detail/UserID[normalize-space(.) != '']
	)[1])
	let $customer-id := banking:as-string((
		$online/Auth/CustomerID[normalize-space(.) != ''],
		$detail/CustomerID[normalize-space(.) != '']
	)[1])
	(: CustomerID darf leer bleiben — kein Fallback auf UserID. Session-Key weiter über UserID. :)
	let $account-key-id :=
		if (normalize-space($bank-user-id) != '') then $bank-user-id
		else if (normalize-space($customer-id) != '') then $customer-id
		else $bank-account
	let $account-key := 'probe_' || $account-key-id || '_' || $bank-account
	let $passport := banking:passport-path($bank, $account-key-id)
	let $secret := banking:passport-secret($bank)
	let $port := if (banking:as-string($online/Port) castable as xs:integer) then xs:integer(banking:as-string($online/Port)) else 443
	let $blz := banking:as-string($detail/BLZ)
	let $bic := banking:as-string($detail/BIC)
	let $iban := banking:as-string($detail/IBAN)
	let $ktnr := normalize-space(string($online/AccountNumber))
	let $auth-override := normalize-space(string($auth-type-override))
	let $auth-type :=
		if ($auth-override castable as xs:integer) then xs:integer($auth-override)
		else if (normalize-space(string($online/Auth/@type)) castable as xs:integer) then xs:integer(string($online/Auth/@type))
		else 901
	let $stored-pin := banking:as-string($online/Auth/PIN)
	let $pin-raw := normalize-space(string($pin-override))
	let $pin :=
		if ($pin-raw != '' and not(matches($pin-raw, '^\*+$'))) then $pin-raw
		else if ($stored-pin != '' and not(matches($stored-pin, '^\*+$'))) then $stored-pin
		else ''
	let $hostname := banking:normalize-fints-host(banking:as-string($online/Hostname))
	(: Probe immer mit Mandanten-korrekten Message-URLs — gespeicherte URLs koennen falsch sein. :)
	let $origin := main:request-origin()
	let $msg-in := $origin || '/api/text/tenants/' || $tenant || '/messages/' || $bank-account || '/send'
	let $msg-out := $origin || '/api/text/tenants/' || $tenant || '/messages/' || $bank-account || '/receive'
	let $auth-header := "Basic " || util:base64-encode('bix-accounting'||':'||'bix-acc')
	let $hbci-version := banking:hbci-module-version()
	let $probe18 := function-lookup(xs:QName("hbci4java:probe"), 18)
	return
		if (not($detail)) then
			<FinTSProbe hbci-module="{$hbci-version}" status="failed" step="bank">
				<Error step="bank">Bankkonto nicht gefunden.</Error>
			</FinTSProbe>
		else if ($bank-user-id = '') then
			<FinTSProbe hbci-module="{$hbci-version}" status="failed" step="auth">
				<Error step="auth">UserID fehlt.</Error>
			</FinTSProbe>
		else if ($pin = '') then
			<FinTSProbe hbci-module="{$hbci-version}" status="failed" step="auth">
				<Error step="auth">PIN fehlt.</Error>
			</FinTSProbe>
		else if (empty($probe18)) then
			(: 0.6.10 und aelter: doppelte probe-Signatur (15+18) → function-lookup(…,18) leer. Ab 0.6.11 nur noch 18-arg. :)
			<FinTSProbe hbci-module="{$hbci-version}" status="failed" step="module">
				<Error step="module">HBCI-Modul 0.6.11+ noetig fuer FinTS-Proof-Report mit MessageIn/Out (aktuell JVM={$hbci-version}, probe18 fehlt). Bitte hbci4java-0.6.11.xar installieren und eXist neu starten.</Error>
				<MessageIn url="{$msg-in}"/>
				<MessageOut url="{$msg-out}"/>
			</FinTSProbe>
		else
			let $raw :=
				banking:as-string($probe18(
					$account-key, "DE", $port, $blz, $bic, $iban, $ktnr,
					$bank-user-id, $customer-id, $secret, $auth-type, $pin,
					$hostname, $passport, "interactive", $msg-in, $msg-out, $auth-header
				))
			let $closed := try { hbci4java:close($account-key) } catch * { () }
			let $parsed :=
				try { parse-xml($raw) } catch * { () }
			return
				if (exists($parsed/FinTSProbe)) then
					let $probe := $parsed/FinTSProbe
					return
						<FinTSProbe>
							{$probe/@*}
							{$probe/*[not(self::SuggestedOnlineBanking)]}
							<SuggestedOnlineBanking>
								{
									if (exists($probe/SuggestedOnlineBanking/Hostname)) then $probe/SuggestedOnlineBanking/Hostname
									else if ($hostname != '') then <Hostname>{$hostname}</Hostname>
									else ()
								}
								{
									if (exists($probe/SuggestedOnlineBanking/Port)) then $probe/SuggestedOnlineBanking/Port
									else <Port>{$port}</Port>
								}
								{$probe/SuggestedOnlineBanking/AccountNumber}
								{
									if (exists($probe/SuggestedOnlineBanking/Passport)) then $probe/SuggestedOnlineBanking/Passport
									else <Passport url="{$passport}"/>
								}
								<MessageIn url="{$msg-in}"/>
								<MessageOut url="{$msg-out}"/>
								{$probe/SuggestedOnlineBanking/Procedures}
								{$probe/SuggestedOnlineBanking/Parameters}
							</SuggestedOnlineBanking>
						</FinTSProbe>
				else
					<FinTSProbe hbci-module="{banking:hbci-module-version()}" status="failed" step="parse">
						<Error step="parse">{$raw}</Error>
					</FinTSProbe>
};

declare function banking:listBankAccounts ($home-data as xs:string, $tenant as xs:string, $year as xs:integer) {
	let $bank-accounts := collection($home-data||'/'||$tenant||'/'||$year)/BankAccount
	return
		<BankAccounts version="1.0">
		{
			for $bank-account in $bank-accounts
			let $span := $bank-account/BankAccountDetail
			where account:in-year(string($span/@valid-from), string($span/@valid-till), $year)
			order by $bank-account/BankAccountDetail/AccountNick
			return
			<BankAccount kto="{$bank-account/@kto}" year="{$year}" hasOnlineBanking="{banking:online-enabled($bank-account)}">
				<BankAccountDetail>
				{
					let $detail := $bank-account/BankAccountDetail
					let $user-id := banking:as-string((
						$detail/OnlineBanking/Auth/UserID[normalize-space(.) != ''],
						$detail/OnlineBanking/Auth/BankUserID[normalize-space(.) != ''],
						$detail/BankUserID[normalize-space(.) != ''],
						$detail/UserID[normalize-space(.) != ''],
						$detail/CustomerID[normalize-space(.) != ''],
						$detail/OnlineBanking/Auth/CustomerID[normalize-space(.) != '']
					)[1])
					return (
						$detail/@*,
						$detail/*[not(self::OnlineBanking or self::BankUserID or self::CustomerID or self::UserID)],
						<UserID>{$user-id}</UserID>
					)
				}
				</BankAccountDetail>
				
				{
					let $credits := $bank-account/Accountings/Accounting/Amount[@type="CREDIT"]
					let $debits := $bank-account/Accountings/Accounting/Amount[@type="DEBIT"]
					let $countAll := count($bank-account/Accountings/Accounting)
					let $countCredits := count($credits) 
					let $countDebits := count($debits)
					return
					if ($countAll != $countCredits + $countDebits) then
						<error test="{count($bank-account/Accountings/Accounting)}">
							{$bank-account/Accountings}
							<values count="{count($credits)}" value="{sum($credits)}">{$credits}</values>
							<values count="{count($debits)}" value="{sum($debits)}">{$debits}</values>
							<values>{$bank-account/Accountings/Accounting/Amount[not(@type=('DEBIT','CREDIT'))]}</values>
						</error>
					else
						<Status movements="{$countAll}" saldoInitAmount="{$bank-account/Accountings/@saldoInitAmount}" saldoClosingAmount="{$bank-account/Accountings/Accounting[last()]/@saldoAmount + $bank-account/Accountings/Accounting[last()]/Amount}">
							<Movement type="credit" count="{$countCredits}" value="{sum($credits)}"/>
							<Movement type="debit" count="{$countDebits}" value="{sum($debits)}"/>
						</Status>
				}
			</BankAccount>
		}
		</BankAccounts>
};


(:
	Take care of online banking data given back (: .../BankAccountDetail/[name()!='OnlineBanking'] :)
:)
declare function banking:getBankAccount ($home-data as xs:string, $tenant as xs:string, $bank-account-id as xs:string, $year as xs:integer) {
	let $bank-account := collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]
	return
		<BankAccount version="1.0" kto="{$bank-account-id}" hasOnlineBanking="{banking:online-enabled($bank-account)}">
			<BankAccountDetail>
				{collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]/BankAccountDetail/@*}
				{collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]/BankAccountDetail/*[name()!='OnlineBanking' and name()!='Notes']}
				<!-- <OnlineBanking> is hidden by security reason -->
				{collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]/BankAccountDetail/Notes}
			</BankAccountDetail>
			{collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]/Accountings}
		</BankAccount>
};


(:
	Take care of online banking data given back (: .../BankAccountDetail/[name()!='OnlineBanking'] :)
:)
declare function banking:getBankAccountDetail ($home-data as xs:string, $tenant as xs:string, $bank-account-id as xs:string, $year as xs:integer) {
	let $bank-account := collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]
	let $detail := $bank-account/BankAccountDetail
	let $online := $detail/OnlineBanking
	let $hbci-version := banking:hbci-module-version()
	(: Detail-GET: AccountNumber optional anzeigen; Pflicht erst bei FinTS-Aufrufen (fints-account-number). :)
	let $fints-account := normalize-space(string($online/AccountNumber))
	return
		<BankAccount version="1.0" kto="{$bank-account-id}" hasOnlineBanking="{banking:online-enabled($bank-account)}" hbci-module="{$hbci-version}" fints-account="{$fints-account}">
			<BankAccountDetail>
				{$detail/@*}
				{$detail/*[not(self::OnlineBanking or self::Notes or self::BankUserID or self::CustomerID or self::UserID)]}
				<OnlineBanking hbci-module="{$hbci-version}" fints-account="{$fints-account}" enabled="{
					if (string($online/@enabled) = 'false') then 'false'
					else if (exists($online/(Auth|Hostname|AccountNumber|MessageIn|MessageOut|Passport|Procedures))) then 'true'
					else 'false'
				}">
					{$online/@*[not(name() = ('hbci-module', 'fints-account', 'enabled'))]}
					{
						(: Auth inkl. PIN für die Bankeinstellungen (UserID/CustomerID/PIN).
						   Legacy: BankUserID/CustomerID lagen früher unter BankAccountDetail. :)
						if (exists($online/Auth) or exists($detail/(BankUserID|UserID|CustomerID))) then
							let $user-id := banking:as-string((
								$online/Auth/UserID[normalize-space(.) != ''],
								$online/Auth/BankUserID[normalize-space(.) != ''],
								$detail/BankUserID[normalize-space(.) != ''],
								$detail/UserID[normalize-space(.) != '']
							)[1])
							let $customer-id := banking:as-string((
								$online/Auth/CustomerID[normalize-space(.) != ''],
								$detail/CustomerID[normalize-space(.) != '']
							)[1])
							return
								<Auth type="{if (exists($online/Auth/@type)) then $online/Auth/@type else '901'}">
									<UserID>{$user-id}</UserID>
									<CustomerID>{$customer-id}</CustomerID>
									<PIN>{banking:as-string($online/Auth/PIN)}</PIN>
								</Auth>
						else ()
					}
					{$online/*[not(self::Auth)]}
				</OnlineBanking>
				{$detail/Notes}
			</BankAccountDetail>
		</BankAccount>
};


declare function banking:listAccountings ($home-data as xs:string, $tenant as xs:string, $bank-account-id as xs:string, $year as xs:integer) {
	let $col := $home-data || '/' || $tenant || '/' || $year
	let $bank-account := collection($col)/BankAccount[@kto eq $bank-account-id]
	(: RefID-Map einmal bauen — sonst O(Buchungen × PaymentTasks). :)
	let $by-ref := local:payments-by-ref(collection($col)/Process/Tasks/PaymentTask)
	return
		<BankAccount version="1.0" kto="{$bank-account-id}" name="{$bank-account/@name}" year="{$year}" hasOnlineBanking="{banking:online-enabled($bank-account)}">
			<Accountings>
				{$bank-account/Accountings/@*}
				{
					for $accounting in $bank-account/Accountings/Accounting
					let $booked := $by-ref(string($accounting/@id))
					return
						<Accounting>
							{$accounting/@*}
							{
								if (empty($booked)) then ()
								else (
									attribute booked { string-join(distinct-values(for $p in $booked return string($p/../../@id)), ' ') },
									attribute booked-amount { sum(for $p in $booked return local:payment-amount($p)) }
								)
							}
							{$accounting/*}
						</Accounting>
				}
			</Accountings>
		</BankAccount>
};


declare function banking:listAccountingIDs ($home-data as xs:string, $tenant as xs:string, $bank-account-id as xs:string, $year as xs:integer) {
	let $bank-account := collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]
	return
		<UsedIDs>
		{
			for $id in $bank-account/Accountings/Accounting/@id
			return	
				<UsedID>{$id/data()}</UsedID>
		}
		</UsedIDs>
};


declare function banking:getAccountingByIban ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $iban as xs:string) {

	<BankAccounts>
	{
		if ($iban != '') then
		
			let $statements := collection($home-data||'/'||$tenant||'/'||$year)
			for $bank-account in $statements/BankAccount
			return 
				<BankAccount kto="{$bank-account/@kto}" name="{$bank-account/BankAccountDetail/AccountName}" nick="{$bank-account/BankAccountDetail/AccountNick}">
				{
					<Accountings version="1.0" tenant="{$tenant}" year="{$year}" iban="{$iban}">
					{
						for $accounting in $bank-account/Accountings/Accounting[IBAN=$iban]
						return
							$accounting
					}
					</Accountings>
				}
				</BankAccount>
		else
			()
	}
	</BankAccounts>
};


declare function banking:getAccountingById($home-data as xs:string, $tenant as xs:string, $bank-account as xs:string?, $year as xs:integer, $payment-id as xs:string) {
	
	if ($bank-account = '' or $year = 0 or $payment-id = '') then
		<error>Mandatory parameter missing</error>
	else
		let $account := if (not($bank-account)) then
				collection($home-data||'/'||$tenant||'/'||$year)/BankAccount/Accountings/Accounting[@id=$payment-id]
			else
				collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account]/Accountings/Accounting[@id=$payment-id]
		return
		if ($account != '') then
			<BankAccount kto="{$account/../../@kto}">
				{$account}
			</BankAccount>
		else
			<error tenant="{$tenant}" year="{$year}" bank-account="{$bank-account}" record="{$payment-id}">
				collection({$home-data||'/'||$tenant||'/'||$year})/BankAccount[@kto='{$bank-account}']/Accountings/Accounting[@id='{$payment-id}'] does not exist.
			</error>

};


declare function banking:getAccountingByIdAsPDF($home-data as xs:string, $home-web-gui as xs:string, $tenant as xs:string, $bank-account as xs:string, $year as xs:integer, $record) {

	if ($bank-account = '' or $year = 0 or string($record) = '') then
		error(xs:QName('docman:getAccountingByIdAsPDF'), "Mandatory parameter missing")
	else
		let $xml := 	<result resource-id="{$record}">
					{banking:getBankAccountDetail($home-data, $tenant, $bank-account, $year)}
					{banking:getAccountingById($home-data, $tenant, $bank-account, $year, $record)}
				</result>
		let $xsl := doc('/db/apps/docman/views/banking_details_html.xsl')

		let $xslParam :=   <parameters>
					<param name="home-web-gui" value="{$home-web-gui}"/>
					<param name="tenant" value="{$tenant}"/>
					<param name="year" value="{$year}"/>
					<param name="resource-id" value="{$record}"/>
					<param name="environment" value="'docman'"/>
				</parameters>
		let $xmlPage := transform:transform($xml, $xsl, $xslParam)

		let $xsl2 := doc('/db/apps/docman/views/templates/taglib-pdf.xsl')

		let $xmlFoPart := transform:transform($xmlPage, $xsl2, $xslParam)

		let $xsl3 := doc('/db/apps/docman/views/templates/generate-pdf.xsl')

		let $xmlFo := transform:transform($xmlFoPart, $xsl3, $xslParam)

		let $pdf := xfo:createPDF($xmlFo)

		return
			$pdf
};


declare function local:movement-change($accounting as element(Accounting)) as xs:double {
	xs:double($accounting/Amount)
	+ (if ($accounting/ExternalCosts castable as xs:double) then xs:double($accounting/ExternalCosts) else 0)
};

declare function local:payment-amount($payment as element(PaymentTask)) as xs:double {
	let $raw := ($payment/Amount/@value[normalize-space(.) != ''], $payment/Amount)[1]
	return if ($raw castable as xs:double) then xs:double($raw) else 0
};

(: PaymentTasks einmal nach RefID indexieren — Lookup O(1) statt Scan. :)
declare function local:payments-by-ref($tasks as element(PaymentTask)*) as map(*) {
	map:merge(
		for $task in $tasks
		let $id := normalize-space(string($task/RefID))
		where $id != ''
		return map:entry($id, $task),
		map { 'duplicates': 'combine' }
	)
};

declare function local:day-of-year($date as xs:date, $year as xs:string) as xs:integer {
	xs:integer(($date - xs:date(concat($year, '-01-01'))) div xs:dayTimeDuration('P1D')) + 1
};

(: Tage einmal gruppieren, Saldo linear fortschreiben — wie courseFromMovements. :)
declare function local:balances-linear(
	$accountings as element(Accounting)*,
	$start-saldo as xs:double,
	$year as xs:string
) as element(Balance)* {
	let $days :=
		for $accounting in $accountings
		let $date := xs:date($accounting/ValueDate)
		group by $date
		order by $date
		return
			<day date="{$date}">{$accounting}</day>
	return local:balances-walk($days, $start-saldo, $year)
};

declare function local:balances-walk(
	$days as element(day)*,
	$saldo as xs:double,
	$year as xs:string
) as element(Balance)* {
	if (empty($days)) then
		()
	else
		let $day := $days[1]
		let $date := xs:date($day/@date)
		let $rows := $day/Accounting
		let $daily := round-half-to-even(sum($rows ! local:movement-change(.)) * 100) div 100
		let $next := round-half-to-even(($saldo + $daily) * 100) div 100
		return (
			<Balance
				date="{$date}"
				day="{local:day-of-year($date, $year)}"
				amount="{format-number($daily, '0.00')}"
				saldo="{format-number($next, '0.00')}">
				{
					for $accounting in $rows
					return
						(: Keine Bookings hier — Lookup war teuer; die Grafik braucht nur id/amount/text. :)
						<Transaction
							id="{$accounting/@id}"
							amount="{format-number(xs:double($accounting/Amount), '0.00')}"
							paymentDetail="{normalize-space(string($accounting/PaymentDetail))}"/>
				}
			</Balance>,
			local:balances-walk(subsequence($days, 2), $next, $year)
		)
};

declare function banking:getAccountBalanceList($home-data as xs:string, $tenant as xs:string, $year as xs:string, $bankAccountId as xs:string) {
	if ($home-data = '' or $tenant = '' or $year = '' or $bankAccountId = '') then
		<error>Mandatory parameter missing</error>

	(: Alle Konten: eine Buchungsliste, ein linearer Saldo-Lauf. :)
	else if ($bankAccountId castable as xs:integer and xs:integer($bankAccountId) = 0) then
		let $col := $home-data || '/' || $tenant || '/' || $year
		let $bankAccounts := collection($col)/BankAccount
		let $start-saldo := sum($bankAccounts/Accountings/@saldoInitAmount)
		return
			<Balances
				tenantId="{$tenant}"
				yearId="{$year}"
				bankAccountId="0"
				bankName="0"
				unit="EUR"
				saldoInitAmount="{$start-saldo}"
				numberOfPaymentTasks="0">
				{ local:balances-linear($bankAccounts/Accountings/Accounting, xs:double($start-saldo), string($year)) }
			</Balances>

	else
		let $col := $home-data || '/' || $tenant || '/' || $year
		let $bankAccount := collection($col)/BankAccount[@kto = $bankAccountId]
		return
			if (empty($bankAccount)) then
				<error>No Bank movements found for {$bankAccountId}</error>
			else
				let $start-saldo := xs:double(($bankAccount/Accountings/@saldoInitAmount, 0)[1])
				return
					<Balances
						tenantId="{$tenant}"
						yearId="{$year}"
						bankAccountId="{$bankAccount/@kto}"
						bankName="{$bankAccount/BankAccountDetail/AccountNick}"
						unit="EUR"
						saldoInitAmount="{$start-saldo}"
						numberOfPaymentTasks="0">
						{ local:balances-linear($bankAccount/Accountings/Accounting, $start-saldo, string($year)) }
					</Balances>
};


declare function banking:importStatementCSV($home-data, $tenant as xs:string, $csv as xs:string, $from as xs:date?, $till as xs:date?, $bank-account as xs:string?, $doImport as xs:boolean?) as element()? {

	let $format-spec-uri := 'banking_csv_format.xml'
	let $csv-format-spec := doc($format-spec-uri)
	let $xmlPlain := csv:csv-to-xml($csv, $csv-format-spec, 'number')
	let $start := if ($from castable as xs:date) then $from else xs:date('2000-01-01') 
	let $end := if ($till castable as xs:date) then $till else current-date()
	let $bank := collection($home-data||'/'||$tenant||'/'||format-date($end,'[Y0000]'))/BankAccount[@kto=$bank-account]
	let $bank-details := $bank/BankAccountDetail
	let $usedIDs := banking:listAccountingIDs ($home-data, $tenant, $bank-account, format-date($till,'[Y0000]'))
	return
(:
	<BankAccountDetail>
		<BankName>Beispiel Bank</BankName>
		<AccountName>Meine Bank Hauptkonto</AccountName>
		<AccountNick>Hauptkonto</AccountNick>
		<KTNR>123456789</KTNR>
		<BLZ>10020030</BLZ>
		<IBAN>DE99100200300123456789</IBAN>
		<BIC>DEUTDEXYMUC</BIC>
		<CustomerID>12345</CustomerID>
		<CustomerName>Meine Firma</CustomerName>	
		<Type>Kontokorrentkonto</Type>
		<CurrencyUnit>EUR</CurrencyUnit>	
		<OnlineBanking>
			<Auth type="901"> <!-- 911:smsTAN | 920:chipTAN optisch | 955:photoTAN -->
				<PIN>12345</PIN>
			</Auth>
			<Hostname/>
			<Port>443</Port>
			<Mesages url="/db/apps/docman/data/bintellix/2019/hbci4java_123456789.xml"/>
			<Passport url=""/>
		</OnlineBanking>
		<Notes/>
	</BankAccountDetail>
:)
	<BankAccount>
		<Accountings from="{$start}" till="{$end}" saldoInitAmount="{$xmlPlain/Saldo/Row/SaldoAmount}">
		{
			let $rows := $xmlPlain/Statement/Row[not(@type='HEADER')]
			let $saldoInitial := xs:double($xmlPlain/Saldo/Row/SaldoAmount)
			for $row at $pos in $rows
			(: WARNING: Last row has to be ignored as it is just a summary :)
			where $pos < count($rows)-1 
			(: filter only Dates of the given period :) 
			where xs:date($row/ValueDate/text()) >= xs:date($start) and xs:date($row/ValueDate/text()) <= xs:date($end)
			return 
				let $saldo := 	$saldoInitial 
						+ sum($xmlPlain/Statement/Row[not(@type='HEADER')][position() le $pos]/DebitAmount[text() castable as xs:double]) 
						+ sum($xmlPlain/Statement/Row[not(@type='HEADER')][position() le $pos]/KreditAmount[text() castable as xs:double])
				let $accountingBase := 
					<Accounting saldoAmount="{format-number($saldo,'0.00')}">
						<ValueDate>{$row/ValueDate/text()}</ValueDate>
						<BookingDate>{$row/BookingDate/text()}</BookingDate>
						<SalesType>
						{
							if (starts-with($row/SalesType, 'SEPA-Dauerauftrag an')) then
								attribute code {"008"}
							else if (starts-with($row/SalesType, 'Kartenzahlung')) then
								attribute code {"083"}
							else if (starts-with($row/SalesType, 'SEPA-Lastschrift von')) then
								attribute code {"105"}
							else if (starts-with($row/SalesType, 'SEPA-Lastschrift (ELV) von')) then
								attribute code {"107"}
							else if (starts-with($row/SalesType, 'SEPA-Überweisung an')) then
								attribute code {"116"}
							else if (starts-with($row/SalesType, 'SEPA-Gutschrift von')) then
								attribute code {"166"} 

							else if (starts-with($row/SalesType, 'SMS-Gebühren für')) then
								attribute code {"835"}
							else if (starts-with($row/SalesType, 'Saldo der Abschlussposten')) then
								attribute code {"835"}
							else if (contains($row/SalesType, ' DEUTSCHE BANK KREDITKARTE ')) then
								attribute code {"835"}
							else
								()
						}
						{	
							$row/SalesType/text()
						}
						</SalesType>
						<Recipient>{$row/Recipient/text()}</Recipient>
						{ 
						if ($row/DivergentRecepient != '') then
							<DivergentRecepient type="{$row/DivergentRecepient/@type/data()}">{$row/DivergentRecepient/text()}</DivergentRecepient>
						else
							()
						}
						<PaymentDetails>
							<PaymentDetail row="1">{$row/PaymentDetails/text()}</PaymentDetail>
						</PaymentDetails>
						<IBAN>{$row/IBAN/text()}</IBAN>
						<BIC>{$row/BIC/text()}</BIC>
						{ 
						if ($row/CustomerRef != '') then
							<CustomerRef>{$row/CustomerRef/text()}</CustomerRef>
						else
							()
						}
						{ 
						if ($row/MandantRef != '') then
							<MandantRef>{$row/MandantRef/text()}</MandantRef>
						else
							()
						}
						{ 
						if ($row/CreditorID) then
							<CreditorID>{$row/CreditorID/text()}</CreditorID>
						else
							()
						}
						{ 
						if ($row/DebitAmount/text() != '') then
								<Amount type="DEBIT">{$row/DebitAmount/text()}</Amount>
						else if ($row/CreditAmount/text() != '') then
								<Amount type="CREDIT">{$row/CreditAmount/text()}</Amount>
						else
							error(xs:QName('docman:transformCSV2XML'), "No Amount (debit or credit) given.")
						}
						{ 
						if ($row/OriginalAmount) then
							<OriginalAmount>{$row/OriginalAmount/text()}</OriginalAmount>
						else
							()
						}
						{ 
						if ($row/ExternalCosts) then
							<ExternalCosts>{$row/ExternalCosts/text()}</ExternalCosts>
						else
							()
						}
						<CurrencyUnit>{$row/CurrencyUnit/text()}</CurrencyUnit>
					</Accounting>
				let $dayCounter := count($xmlPlain/Statement/Row[not(@type='HEADER')][position() lt $pos]/ValueDate[text()=$row/ValueDate/text()])
				let $accounting := local:updateAccountingID($bank-details/IBAN, $dayCounter, $accountingBase)
				let $schema := doc('/db/apps/docman/resources/Bank.xsd')
				return
					if (not(validation:jaxv($accounting, $schema))) then
						error(xs:QName('docman:NotSchemaConform'),'The bank statement CSV import can not be handled, as it is not schema conform.', validation:jaxv-report($accounting, $schema))
					else if ($doImport = true()) then
						if ($accounting/@id = $usedIDs/UsedID) then
							<update>{update replace $bank//Accountings/Accounting[@id = $accounting/@id] with $accounting}</update>
						else
							<insert>{update insert $accounting into $bank//Accountings}</insert>
					else
						$accounting
		}
		</Accountings>
	</BankAccount>
};



(: Jamaica/Jameica-Hibiscus (Willuhn) ist gröber als FinTS.
   Vorhandene Bewegungen bleiben: gleiche ID oder gleicher Buchungsschlüssel
   (Valuta, Betrag, Richtung, IBAN bzw. Name) wird nicht ersetzt, nur ergänzt. :)

declare function local:hibiscus-parse($body as item()*) as document-node()? {
	if (empty($body)) then ()
	else if ($body instance of document-node()) then $body
	else if ($body instance of element()) then document { $body }
	else
		try { parse-xml(replace(string($body), '^\x{FEFF}', '')) } catch * { () }
};

declare function local:hibiscus-field($object as element(), $name as xs:string) as xs:string {
	normalize-space(string($object/*[local-name() = $name][1]))
};

declare function local:hibiscus-object-id($object as element()) as xs:string {
	let $attr := normalize-space(string($object/@id))
	return if ($attr != '') then $attr else local:hibiscus-field($object, 'id')
};

declare function local:hibiscus-kind($doc as document-node(), $token as xs:string) as element()* {
	$doc//*[local-name() = 'object'][contains(string((@type, @class)[1]), $token)]
};

declare function local:hibiscus-date($value as xs:string) as xs:date? {
	let $v := normalize-space($value)
	return
		if ($v castable as xs:date) then xs:date($v)
		else if ($v castable as xs:dateTime) then xs:date(xs:dateTime($v))
		else if (matches($v, '^\d{4}-\d{2}-\d{2}')) then xs:date(substring($v, 1, 10))
		else if (matches($v, '^\d{1,2}\.\d{1,2}\.\d{4}')) then
			let $p := tokenize(replace($v, '^(\d{1,2}\.\d{1,2}\.\d{4}).*$', '$1'), '\.')
			return xs:date(concat($p[3], '-', format-number(xs:integer($p[2]), '00'), '-', format-number(xs:integer($p[1]), '00')))
		else if (matches($v, '^\d{8}')) then
			xs:date(concat(substring($v, 1, 4), '-', substring($v, 5, 2), '-', substring($v, 7, 2)))
		else ()
};

declare function local:hibiscus-decimal($value as xs:string) as xs:decimal? {
	let $clean := translate(normalize-space($value), '−', '-')
	let $num := replace($clean, '[^0-9,.\-]', '')
	let $dot :=
		if (matches($num, '^-?\d{1,3}(\.\d{3})+(,\d+)?$')) then translate(translate($num, '.', ''), ',', '.')
		else if (matches($num, '^-?\d{1,3}(,\d{3})+(\.\d+)?$')) then translate($num, ',', '')
		else translate($num, ',', '.')
	return if ($dot castable as xs:decimal) then xs:decimal($dot) else ()
};

declare function local:same-number($a as xs:string, $b as xs:string) as xs:boolean {
	$a != '' and $b != '' and (
		$a = $b
		or ($a castable as xs:integer and $b castable as xs:integer and xs:integer($a) = xs:integer($b))
	)
};

declare function local:hibiscus-lines($object as element()) as xs:string* {
	let $nl := codepoints-to-string(10)
	for $raw in (
		local:hibiscus-field($object, 'zweck'),
		local:hibiscus-field($object, 'zweck2'),
		local:hibiscus-field($object, 'zweck3')
	)
	let $marked := replace($raw, '(^|\s)((ABWA|CHGS|CRED|CREF|EREF|KREF|MREF|OAMT|SVWZ)\+)', concat('$1', $nl, '$2'))
	return
		for $line in tokenize($marked, '\r\n|\n|\r')
		let $text := normalize-space($line)
		where $text != ''
		return $text
};

declare function local:sepa-value($lines as xs:string*, $code as xs:string) as xs:string {
	let $prefix := concat($code, '+')
	let $hit := ($lines[starts-with(., $prefix)])[1]
	return if ($hit) then normalize-space(substring($hit, string-length($prefix) + 1)) else ''
};

declare function local:sepa-tag($line as xs:string) as xs:boolean {
	matches($line, '^(ABWA|CHGS|CRED|CREF|EREF|KREF|MREF|OAMT|SVWZ)\+')
};

declare function local:gv-label($code as xs:string, $art as xs:string) as xs:string {
	if ($code = '008') then 'Dauerauftrag Belastung'
	else if ($code = '082') then 'Einzahlungen'
	else if ($code = '083') then 'Auszahlungen'
	else if ($code = '105') then 'SEPA Direct Debit (Einzelbuchung-Soll, Core)'
	else if ($code = '106') then 'SEPA Cards Clearing (Einzelbuchung-Soll)'
	else if ($code = '107') then 'SEPA Direct Debit (Einzelbuchung-Soll, mit Karte am PoS)'
	else if ($code = '116') then 'SEPA Credit Transfer (Einzelbuchung-Soll)'
	else if ($code = '117') then 'SEPA Credit Transfer (Dauerauftrag-Soll)'
	else if ($code = '152') then 'SEPA Dauerauftragsgutschrift'
	else if ($code = '166') then 'SEPA Credit Transfer (Einzelbuchung-Haben)'
	else if ($code = '181') then 'SEPA Direct Debit (Haben Wiedergutschrift, Core)'
	else if ($code = '805') then 'Abschluss'
	else if ($code = '835') then 'Sonstige nicht definierte GV-Arten'
	else if ($art != '') then $art
	else if ($code != '') then concat('GV ', $code)
	else 'Umsatz'
};

declare function local:hibiscus-accounting($umsatz as element(), $currency as xs:string) as element(Accounting)? {
	let $value-date := local:hibiscus-date(local:hibiscus-field($umsatz, 'valuta'))
	let $booking-date := (local:hibiscus-date(local:hibiscus-field($umsatz, 'datum')), $value-date)[1]
	let $amount := local:hibiscus-decimal(local:hibiscus-field($umsatz, 'betrag'))
	return
		if (empty($value-date) or empty($booking-date) or empty($amount)) then ()
		else
			let $lines := local:hibiscus-lines($umsatz)
			let $svwz-at := (for $line at $i in $lines where starts-with($line, 'SVWZ+') return $i)[1]
			let $payment-lines :=
				if ($svwz-at) then
					for $line at $i in $lines
					where $i ge $svwz-at and not(local:sepa-tag($line) and not(starts-with($line, 'SVWZ+')))
					return if (starts-with($line, 'SVWZ+')) then normalize-space(substring($line, 6)) else $line
				else
					$lines[not(local:sepa-tag(.))]
			let $usage-lines :=
				if ($svwz-at) then
					for $line at $i in $lines
					where $i lt $svwz-at and not(local:sepa-tag($line))
					return $line
				else ()
			let $payment := normalize-space(string-join($payment-lines, ' '))
			let $usage := normalize-space(string-join($usage-lines, ' '))
			let $gv := local:hibiscus-field($umsatz, 'gvcode')
			let $art := local:hibiscus-field($umsatz, 'art')
			let $saldo := (local:hibiscus-decimal(local:hibiscus-field($umsatz, 'saldo')), xs:decimal(0))[1]
			let $oid := local:hibiscus-object-id($umsatz)
			let $recipient := local:hibiscus-field($umsatz, 'empfaenger_name')
			let $iban := upper-case(replace(local:hibiscus-field($umsatz, 'empfaenger_konto'), '\s', ''))
			let $bic := upper-case(replace(local:hibiscus-field($umsatz, 'empfaenger_blz'), '\s', ''))
			let $customer :=
				let $direct := local:hibiscus-field($umsatz, 'customerref')
				let $from-line := (local:sepa-value($lines, 'CREF'), local:sepa-value($lines, 'KREF'))[normalize-space(.) != ''][1]
				let $value := if ($direct != '') then $direct else string($from-line)
				return if ($value = '' or upper-case($value) = 'NONREF') then '' else $value
			let $end-to-end :=
				let $direct := local:hibiscus-field($umsatz, 'endtoendid')
				let $from-line := local:sepa-value($lines, 'EREF')
				let $value := if ($direct != '') then $direct else $from-line
				return if ($value = '' or upper-case($value) = 'NOTPROVIDED') then '' else $value
			let $mandate :=
				let $direct := local:hibiscus-field($umsatz, 'mandateid')
				let $from-line := local:sepa-value($lines, 'MREF')
				return if ($direct != '') then $direct else $from-line
			let $creditor := local:sepa-value($lines, 'CRED')
			let $abwa := local:sepa-value($lines, 'ABWA')
			let $charges := local:sepa-value($lines, 'CHGS')
			let $original := local:sepa-value($lines, 'OAMT')
			let $unit := if (matches($currency, '^[A-Za-z]{3}$')) then upper-case($currency) else 'EUR'
			return
				<Accounting
					origin="Hibiscus"
					saldoAmount="{format-number($saldo, '0.00')}"
					saldoTimestamp="{concat(format-date($booking-date, '[Y0000]-[M00]-[D00]'), 'T00:00:00')}"
					isStorno="{if (contains(lower-case($art), 'storno')) then 'true' else 'false'}">
					{ if ($oid != '') then attribute oid { $oid } else () }
					{ if (matches($gv, '^1\d\d$')) then attribute isSepa { 'true' } else () }
					<SalesType key="{$gv}">{local:gv-label($gv, $art)}</SalesType>
					<BookingDate>{format-date($booking-date, '[Y0000]-[M00]-[D00]')}</BookingDate>
					<ValueDate>{format-date($value-date, '[Y0000]-[M00]-[D00]')}</ValueDate>
					{ if ($end-to-end != '') then <EndToEndRef>{$end-to-end}</EndToEndRef> else () }
					{ if ($customer != '') then <CustomerRef>{$customer}</CustomerRef> else () }
					{ if ($mandate != '') then <MandantRef>{$mandate}</MandantRef> else () }
					{ if ($creditor != '') then <CreditorID>{$creditor}</CreditorID> else () }
					{ if ($original != '') then <OriginalAmount>{$original}</OriginalAmount> else () }
					{ if ($charges != '') then <ExternalCosts>{$charges}</ExternalCosts> else () }
					<Amount type="{if ($amount lt 0) then 'DEBIT' else 'CREDIT'}">{format-number($amount, '0.00')}</Amount>
					<CurrencyUnit>{$unit}</CurrencyUnit>
					{ if ($abwa != '') then <DivergentRecepient type="ABWA">{$abwa}</DivergentRecepient> else () }
					{ if ($recipient != '') then <Recipient>{$recipient}</Recipient> else () }
					{ if ($iban != '') then <IBAN>{$iban}</IBAN> else () }
					{ if ($bic != '') then <BIC>{$bic}</BIC> else () }
					{ if ($payment != '') then <PaymentDetail>{$payment}</PaymentDetail> else () }
					{ if ($usage != '') then <Usage>{$usage}</Usage> else () }
				</Accounting>
};

(: Umsatz-Export ohne KontoImpl: eine Hülle je konto_id, Zuordnung über die UI. :)
declare function local:hibiscus-synthetic-account($id as xs:string) as element(BankAccount) {
	<BankAccount kto="{$id}" hibiscus-id="{$id}" iban="" blz="" name="{concat('Hibiscus-Konto ', $id)}" holder="" currency="EUR" origin="Hibiscus">
		<BankAccountDetail>
			<BankName/>
			<AccountName>{concat('Hibiscus-Konto ', $id)}</AccountName>
			<AccountNick>{concat('Hibiscus-Konto ', $id)}</AccountNick>
			<KTNR>{$id}</KTNR>
			<BLZ/>
			<IBAN/>
			<BIC/>
			<CustomerName/>
			<CurrencyUnit>EUR</CurrencyUnit>
			<Notes/>
		</BankAccountDetail>
	</BankAccount>
};

declare function local:hibiscus-shell($konto as element()) as element(BankAccount) {
	let $id := local:hibiscus-object-id($konto)
	let $kto-raw := local:hibiscus-field($konto, 'kontonummer')
	let $kto := if ($kto-raw != '') then $kto-raw else concat('id', $id)
	let $iban := upper-case(replace(local:hibiscus-field($konto, 'iban'), '\s', ''))
	let $blz := local:hibiscus-field($konto, 'blz')
	let $bic := upper-case(replace(local:hibiscus-field($konto, 'bic'), '\s', ''))
	let $name := local:hibiscus-field($konto, 'name')
	let $holder := local:hibiscus-field($konto, 'bezeichnung')
	let $notes := (local:hibiscus-field($konto, 'notes'), local:hibiscus-field($konto, 'kommentar'))[normalize-space(.) != ''][1]
	let $raw-cur := upper-case((local:hibiscus-field($konto, 'waehrung'), local:hibiscus-field($konto, 'currency'))[normalize-space(.) != ''][1])
	let $currency := if (matches(string($raw-cur), '^[A-Z]{3}$')) then string($raw-cur) else 'EUR'
	return
		<BankAccount kto="{$kto}" hibiscus-id="{$id}" iban="{$iban}" blz="{$blz}" name="{$name}" holder="{$holder}" currency="{$currency}" origin="Hibiscus">
			<BankAccountDetail>
				<BankName/>
				<AccountName>{if ($name != '') then $name else concat('Konto ', $id)}</AccountName>
				<AccountNick>{$name}</AccountNick>
				<KTNR>{$kto}</KTNR>
				<BLZ>{$blz}</BLZ>
				<IBAN>{$iban}</IBAN>
				<BIC>{$bic}</BIC>
				<CustomerName>{string($holder)}</CustomerName>
				<CurrencyUnit>{$currency}</CurrencyUnit>
				<Notes>{string($notes)}</Notes>
			</BankAccountDetail>
		</BankAccount>
};

declare function local:select-hibiscus-account($accounts as element(BankAccount)*, $wanted as xs:string, $bank as element(BankAccount)?) as element(BankAccount)? {
	if ($wanted != '') then
		($accounts[
			@kto = $wanted
			or upper-case(string(@iban)) = upper-case($wanted)
			or local:same-number(string(@kto), $wanted)
		])[1]
	else if (count($accounts) = 1) then $accounts
	else if (empty($bank)) then ()
	else
		let $iban := upper-case(replace(normalize-space(string($bank/BankAccountDetail/IBAN)), '\s', ''))
		let $ktnr := normalize-space(string($bank/BankAccountDetail/KTNR))
		let $kto := normalize-space(string($bank/@kto))
		let $blz := normalize-space(string($bank/BankAccountDetail/BLZ))
		let $by-iban := $accounts[string(@iban) = $iban][$iban != '']
		let $by-blz := $accounts[local:same-number(string(@kto), $ktnr) and string(@blz) = $blz][$blz != '' and $ktnr != '']
		let $by-kto := $accounts[local:same-number(string(@kto), $ktnr) or local:same-number(string(@kto), $kto)]
		return
			if (count($by-iban) = 1) then $by-iban
			else if (count($by-blz) = 1) then $by-blz
			else if (count($by-kto) = 1) then $by-kto
			else ()
};

declare function local:money-key($value as xs:string?) as xs:string {
	let $n := local:hibiscus-decimal(string($value))
	return format-number(abs(($n, xs:decimal(0))[1]), '0.00')
};

declare function local:movement-key($accounting as element(Accounting)) as xs:string {
	let $iban := upper-case(replace(normalize-space(string($accounting/IBAN)), '\s', ''))
	let $party :=
		if ($iban != '') then $iban
		else upper-case(normalize-space(replace(string($accounting/Recipient), '\s+', ' ')))
	return string-join((
		normalize-space(string($accounting/ValueDate)),
		local:money-key(string($accounting/Amount)),
		upper-case(normalize-space(string($accounting/Amount/@type))),
		$party
	), '|')
};

declare function local:kept-line($row as element(Accounting), $reason as xs:string) as element(kept) {
	<kept reason="{$reason}" id="{string($row/@id)}" valueDate="{string($row/ValueDate)}" amount="{normalize-space(string($row/Amount))}" type="{string($row/Amount/@type)}" recipient="{normalize-space(string($row/Recipient))}"/>
};

declare function local:pending-line($row as element(Accounting)) as element(pending) {
	<pending valueDate="{string($row/ValueDate)}" amount="{normalize-space(string($row/Amount))}" type="{string($row/Amount/@type)}" recipient="{normalize-space(string($row/Recipient))}">
		{$row}
	</pending>
};

declare function local:hibiscus-decisions($incoming as element(Accounting)*, $existing as element(Accounting)*) as element()* {
	let $used := distinct-values($existing/@id)
	let $id-hits := $incoming[@id = $used]
	let $fresh := $incoming[not(@id = $used)]
	let $pool := $existing[not(@id = $id-hits/@id)]
	return (
		for $row in $id-hits return local:kept-line($row, 'id'),
		for $row in $fresh
		group by $key := local:movement-key($row)
		let $left := count($pool[local:movement-key(.) = $key])
		return (
			for $item in subsequence($row, 1, $left) return local:kept-line($item, 'existing'),
			for $item in subsequence($row, $left + 1) return local:pending-line($item)
		)
	)
};

declare function banking:importHibiscus($home-data as xs:string, $tenant as xs:string, $xmlHibiscus as item(), $from as xs:date?, $till as xs:date?, $hibiscusAccount as xs:string?, $bank-account as xs:string?, $doImport as xs:boolean?) as element()? {
	let $start := if ($from castable as xs:date) then xs:date($from) else xs:date('2000-01-01')
	let $end := if ($till castable as xs:date) then xs:date($till) else current-date()
	let $doc := local:hibiscus-parse($xmlHibiscus)
	let $konten := if ($doc) then local:hibiscus-kind($doc, 'KontoImpl') else ()
	let $umsaetze := if ($doc) then local:hibiscus-kind($doc, 'UmsatzImpl') else ()
	let $shells :=
		if (exists($konten)) then
			for $konto in $konten return local:hibiscus-shell($konto)
		else
			for $id in distinct-values(
				for $ums in $umsaetze
				let $kid := local:hibiscus-field($ums, 'konto_id')
				return if ($kid = '') then '0' else $kid
			)
			return local:hibiscus-synthetic-account($id)
	let $year := format-date($end, '[Y0000]')
	let $bank :=
		if (normalize-space(string($bank-account)) = '') then ()
		else (collection($home-data || '/' || $tenant || '/' || $year)/BankAccount[@kto = $bank-account])[1]
	let $want := normalize-space(string($hibiscusAccount))
	let $selected := local:select-hibiscus-account($shells, $want, $bank)
	let $built :=
		for $ums in $umsaetze
		let $raw-kid := local:hibiscus-field($ums, 'konto_id')
		let $kid := if ($raw-kid = '' and empty($konten)) then '0' else $raw-kid
		let $currency := string(($shells[@hibiscus-id = $kid]/@currency, 'EUR')[1])
		let $acc := local:hibiscus-accounting($ums, $currency)
		where exists($acc)
		order by $kid, string($acc/ValueDate), local:hibiscus-object-id($ums)
		return <built konto="{$kid}">{$acc}</built>
	let $selected-rows := if ($selected) then $built[@konto = $selected/@hibiscus-id]/Accounting else ()
	let $with-ids :=
		if (exists($selected) and exists($bank) and exists($selected-rows)) then
			local:updateAccountingID(string($bank/BankAccountDetail/IBAN), (), <Accountings saldoInitAmount="0.00">{$selected-rows}</Accountings>)
		else if (exists($selected-rows)) then
			<Accountings saldoInitAmount="0.00">{$selected-rows}</Accountings>
		else
			<Accountings saldoInitAmount="0.00"/>
	let $in-range := $with-ids/Accounting[xs:date(ValueDate) >= $start and xs:date(ValueDate) <= $end]
	let $existing := if ($bank) then $bank/Accountings/Accounting else ()
	let $plan := if (exists($selected) and exists($bank)) then local:hibiscus-decisions($in-range, $existing) else ()
	let $new-rows := $plan[self::pending]/Accounting
	let $raw-selected :=
		if (empty($selected)) then 0
		else count($umsaetze[
			(if (local:hibiscus-field(., 'konto_id') = '' and empty($konten)) then '0' else local:hibiscus-field(., 'konto_id'))
			= string($selected/@hibiscus-id)
		])
	let $invalid := if ($selected) then $raw-selected - count($built[@konto = $selected/@hibiscus-id]) else 0
	let $bank-missing := normalize-space(string($bank-account)) != '' and empty($bank)
	let $unknown := $want != '' and empty($selected) and exists($shells)
	let $ambiguous := $want = '' and count($shells) gt 1 and empty($selected)
	let $ready := exists($selected) and exists($bank) and not($unknown)
	let $schema := doc('/db/apps/docman/resources/Bank.xsd')
	let $check := <Accountings saldoInitAmount="0.00">{$new-rows}</Accountings>
	let $schema-ok := empty($new-rows) or (exists($schema) and validation:jaxv($check, $schema))
	let $schema-report := if ($schema-ok or empty($new-rows)) then () else validation:jaxv-report($check, $schema)
	let $error-code :=
		if (empty($doc)) then 'PARSE'
		else if (empty($shells)) then 'FORMAT'
		else if ($start gt $end) then 'PERIOD'
		else if ($bank-missing) then 'NO_BANK'
		else if ($unknown) then 'HIBISCUS_UNKNOWN'
		else if ($ambiguous) then 'HIBISCUS_ACCOUNT'
		else if (not($schema-ok)) then 'SCHEMA'
		else ''
	let $error-text :=
		if ($error-code = 'PARSE') then 'Die Datei ist kein lesbares XML.'
		else if ($error-code = 'FORMAT') then 'Die Datei enthält kein Jamaica-Hibiscus-Export (Jameica/Willuhn, KontoImpl).'
		else if ($error-code = 'PERIOD') then 'Der Zeitraum ist ungültig.'
		else if ($error-code = 'NO_BANK') then concat('Kein Bankkonto ', $bank-account, ' im Jahr ', $year, '.')
		else if ($error-code = 'HIBISCUS_UNKNOWN') then concat('Das Hibiscus-Konto ', $want, ' kommt in der Datei nicht vor.')
		else if ($error-code = 'HIBISCUS_ACCOUNT') then 'Die Datei enthält mehrere Hibiscus-Konten. Bitte das Konto wählen, das zu diesem Docman-Konto gehört.'
		else if ($error-code = 'SCHEMA') then normalize-space(string($schema-report))
		else ''
	let $can-write := $doImport = true() and $ready and $error-code = ''
	return
		<HibiscusImport>
			<Parameter>
				<From>{format-date($start, '[Y0000]-[M00]-[D00]')}</From>
				<Till>{format-date($end, '[Y0000]-[M00]-[D00]')}</Till>
				<BankAccount>{$bank-account}</BankAccount>
				<HibiscusAccount>{if ($selected) then string($selected/@kto) else $want}</HibiscusAccount>
				<Import>{if ($doImport = true()) then 'yes' else 'no'}</Import>
			</Parameter>
			<HibiscusAccounts>
				{
					for $shell in $shells
					let $id := string($shell/@hibiscus-id)
					let $is-sel := exists($selected) and $id = string($selected/@hibiscus-id)
					return
						<Account
							kto="{string($shell/@kto)}"
							iban="{string($shell/@iban)}"
							blz="{string($shell/@blz)}"
							name="{string($shell/@name)}"
							holder="{string($shell/@holder)}"
							count="{count($built[@konto = $id])}"
							inRange="{count($built[@konto = $id]/Accounting[xs:date(ValueDate) >= $start and xs:date(ValueDate) <= $end])}"
							matched="{if ($is-sel) then 'true' else 'false'}"/>
				}
			</HibiscusAccounts>
			<Summary
				ready="{if ($ready and $error-code = '') then 'true' else 'false'}"
				inserted="{count($plan[self::pending])}"
				kept="{count($plan[self::kept])}"
				total="{count($in-range)}"
				invalid="{$invalid}"
				hibiscus-account="{if ($selected) then string($selected/@kto) else ''}"/>
			<Note>Jamaica-Hibiscus-Daten sind ungenauer als FinTS. Vorhandene Kontobewegungen werden nicht ersetzt, es werden nur fehlende Umsätze ergänzt.</Note>
			{ if ($error-code != '') then <error code="{$error-code}">{$error-text}</error> else () }
			<BankAccounts>
				{
					for $shell in $shells
					let $is-sel := exists($selected) and string($shell/@hibiscus-id) = string($selected/@hibiscus-id)
					return
						<BankAccount>
							{$shell/@*}
							{ attribute matched { if ($is-sel) then 'true' else 'false' } }
							{ attribute movementCount { count($built[@konto = $shell/@hibiscus-id]) } }
							{$shell/*}
							{ if ($is-sel) then <Accountings saldoInitAmount="0.00">{$in-range}</Accountings> else () }
						</BankAccount>
				}
			</BankAccounts>
			{ if ($can-write) then <import status="fine"/> else () }
			{ subsequence($plan[self::kept], 1, 12) }
			{ subsequence($plan[self::pending], 1, 12) }
			{
				if (not($can-write) or empty($new-rows)) then ()
				else if (empty($bank/Accountings)) then
					<insert status="fine">{
						update insert <Accountings saldoInitAmount="0.00">{$new-rows}</Accountings> into $bank
					}</insert>
				else
					for $row in $new-rows
					order by string($row/ValueDate), string($row/@id)
					return <insert status="fine">{update insert $row into $bank/Accountings}</insert>
			}
		</HibiscusImport>
};



declare function banking:updateViaFinTS ($home-data, $tenant as xs:string, $bank-account as xs:string, $year as xs:integer, $from as xs:date?, $till as xs:date?, $doImport as xs:boolean?) {
	banking:updateViaFinTS($home-data, $tenant, $bank-account, $year, $from, $till, $doImport, 'interactive')
};

declare function banking:updateViaFinTS ($home-data, $tenant as xs:string, $bank-account as xs:string, $year as xs:integer, $from as xs:date?, $till as xs:date?, $doImport as xs:boolean?, $mode as xs:string) {
	let $start := if ($from castable as xs:date) then xs:date($from) else format-date(current-dateTime()-xs:dayTimeDuration('P90D'),'[Y0000]-[M00]-[D00]') 
	let $end := if ($till castable as xs:date) then xs:date($till) else format-date(current-dateTime()-xs:dayTimeDuration('P1D'),'[Y0000]-[M00]-[D00]')
	let $bank := (collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account])[1]
	let $_ := banking:require-online-enabled($bank)
	let $usedIDs := banking:listAccountingIDs ($home-data, $tenant, $bank-account, xs:integer(format-date($till,'[Y0000]')))
	let $detail := $bank/BankAccountDetail
	let $online := $detail/OnlineBanking
	(: FinTS NEED_USERID / NEED_CUSTOMERID: Auth/UserID bzw. Auth/CustomerID (Legacy: Detail/BankUserID).
	   CustomerID darf leer an die Bank gehen (kein UserID-Fallback).
	   Session-/Passport-Key bevorzugt UserID, sonst CustomerID.
	   Keep filename-safe (no '#') because hbci4j writes passport_<key>.dat. :)
	let $bank-user-id := banking:as-string((
		$online/Auth/UserID[normalize-space(.) != ''],
		$online/Auth/BankUserID[normalize-space(.) != ''],
		$detail/BankUserID[normalize-space(.) != ''],
		$detail/UserID[normalize-space(.) != '']
	)[1])
	let $customer-id := banking:as-string((
		$online/Auth/CustomerID[normalize-space(.) != ''],
		$detail/CustomerID[normalize-space(.) != '']
	)[1])
	let $account-key-id :=
		if (normalize-space($bank-user-id) != '') then $bank-user-id
		else if (normalize-space($customer-id) != '') then $customer-id
		else $bank-account
	let $account-key := $account-key-id || '_' || $bank-account
	let $passport := banking:passport-path($bank, $account-key)
	let $secret := banking:passport-secret($bank)
	let $mode-eff := if ($mode = 'auto') then 'auto' else 'interactive'
	(: Java signatures need typed atoms; as-string is only for text fields / return values. :)
	let $port := if (banking:as-string($online/Port) castable as xs:integer) then xs:integer(banking:as-string($online/Port)) else 443
	let $blz := xs:long(banking:as-string($detail/BLZ))
	let $bic := banking:as-string($detail/BIC)
	let $iban := banking:as-string($detail/IBAN)
	let $ktnr := banking:fints-account-number($bank)
	let $auth-type := xs:integer(banking:as-string($online/Auth/@type))
	let $pin := banking:as-string($online/Auth/PIN)
	let $message-in-url := banking:as-string($online/MessageIn/@url)
	let $message-out-url := banking:as-string($online/MessageOut/@url)

	return
		if (not($detail)) then
			error(xs:QName('docman:NoValidBankAccount'),'The bank account &apos;'||$bank-account||'&apos; for year &apos;'||$year||'&apos; within '||$from||' and '||$till||' is not valid.')
		else
			let $authHeader := "Basic " || util:base64-encode('bix-accounting'||':'||'bix-acc')
			
			(: Genau ein Init-Versuch pro API-Aufruf: kein automatischer Retry, um Sperr-Risiko zu vermeiden. :)
			let $bank-statement-init := banking:hbci-initialize($account-key, $port, $blz, $bic, $iban, $ktnr, $bank-user-id, $customer-id, $secret, $auth-type, $pin, $message-in-url, $message-out-url, $authHeader, $passport, $mode-eff)
			let $init-text := banking:as-string($bank-statement-init)
			return
				let $hbci-version := banking:hbci-module-version()
				return
				if (contains($init-text, 'SCA_REQUIRED')) then
					let $closed := try { hbci4java:close($account-key) } catch * { () }
					return
						<error code="SCA_REQUIRED" mode="{$mode-eff}" passport="{$passport}" hbci-module="{$hbci-version}" fints-account="{$ktnr}">
							<bank-statement-init>{$init-text}</bank-statement-init>
						</error>
				else if (contains($init-text, 'unerwarteter Fehler')
					or contains($init-text, 'initialize failed')
					or contains($init-text, 'kann kein Passport')
					or contains($init-text, 'already exist')) then
					let $closed := try { hbci4java:close($account-key) } catch * { () }
					return
						<error url="hbci4java:initialize" passport="{$passport}" mode="{$mode-eff}" hbci-module="{$hbci-version}" fints-account="{$ktnr}">
							<bank-statement-init>{$init-text}</bank-statement-init>
						</error>
				else
					let $bank-statement-text := hbci4java:getTransactions($account-key, $start, $end)
					let $bank-statement-close := hbci4java:close($account-key)
					return
						if (starts-with($bank-statement-text,"<BankAccount")) then
							let $bank-statement-fints := parse-xml($bank-statement-text)
							let $bank-statement := local:updateAccountingID($bank/BankAccountDetail/IBAN, (), $bank-statement-fints)
							let $schema := doc('/db/apps/docman/resources/Bank.xsd')
							return
							(
								(: if (not(validation:jaxv($bank-statement, $schema))) then
									error(xs:QName('docman:NotSchemaConform'),'The HBCI/FinTS update can not be handled, as it is not schema conform.', validation:jaxv-report($bank-statement, $schema))
								else :)
								if ($doImport) then
									for $accounting in $bank-statement//Accountings/Accounting[xs:date(ValueDate) >= $start and xs:date(ValueDate) <= $end]
									order by $accounting/ValueDate
									return
										if ($accounting/@id = $usedIDs/UsedID) then
											<update status="fine">{update replace $bank//Accountings/Accounting[@id = $accounting/@id] with $accounting}</update>
										else
											<insert status="fine">{update insert $accounting into $bank//Accountings}</insert>
								else
									()
							,
								$bank-statement
							)
						else if (contains(string($bank-statement-text), 'SCA_REQUIRED')) then
							<error code="SCA_REQUIRED" mode="{$mode-eff}" passport="{$passport}" hbci-module="{$hbci-version}" fints-account="{$ktnr}">
								<bank-statement-init>{$bank-statement-init}</bank-statement-init>
								<bank-statement-text>{$bank-statement-text}</bank-statement-text>
								<bank-statement-close>{$bank-statement-close}</bank-statement-close>
							</error>
						else
							<error url="{concat('hbci4java:getTransactions(',$account-key,',',$start,',',$end,')')}" passport="{$passport}" mode="{$mode-eff}" hbci-module="{$hbci-version}" fints-account="{$ktnr}">
								<bank-statement-init>{$bank-statement-init}</bank-statement-init>
								<bank-statement-text>{$bank-statement-text}</bank-statement-text>
								<bank-statement-close>{$bank-statement-close}</bank-statement-close>
							</error>
};


(: AccountNumber: Incoming-Text, sonst Stored, sonst KTNR aus Legacy-Detail. :)
declare function local:merge-account-number($incoming as element(OnlineBanking)?, $stored as element(OnlineBanking)?, $legacy-detail as element()?) as xs:string {
	let $from-in := normalize-space(string($incoming/AccountNumber))
	let $from-st := normalize-space(string($stored/AccountNumber))
	let $from-kt := normalize-space(string($legacy-detail/KTNR))
	return ($from-in[.] , $from-st[.] , $from-kt[.] , '')[1]
};

declare function local:mergeOnlineBanking($incoming as element(OnlineBanking)?, $stored as element(OnlineBanking)?, $legacy-detail as element()?) as element(OnlineBanking)? {
	if (empty($incoming) or empty($incoming/*)) then
		$stored
	else if (empty($stored) or empty($stored/*)) then
		(: Incoming ohne Stored: Auth-IDs ggf. aus Legacy-Detail übernehmen. :)
		let $auth-type := if (normalize-space(string($incoming/Auth/@type)) != '') then string($incoming/Auth/@type) else '901'
		let $user-id :=
			if (exists($incoming/Auth/UserID)) then string($incoming/Auth/UserID)
			else if (exists($incoming/Auth/BankUserID)) then string($incoming/Auth/BankUserID)
			else banking:as-string(($legacy-detail/BankUserID, $legacy-detail/UserID)[1])
		let $customer-id :=
			if (exists($incoming/Auth/CustomerID)) then string($incoming/Auth/CustomerID)
			else banking:as-string($legacy-detail/CustomerID)
		let $pin := string($incoming/Auth/PIN)
		let $account-number := local:merge-account-number($incoming, (), $legacy-detail)
		return
			<OnlineBanking>
				{$incoming/@*[not(name() = ('hbci-module', 'fints-account'))]}
				<Auth type="{$auth-type}">
					<UserID>{$user-id}</UserID>
					<CustomerID>{$customer-id}</CustomerID>
					<PIN>{$pin}</PIN>
				</Auth>
				{
					if ($account-number != '') then <AccountNumber>{$account-number}</AccountNumber> else ()
				}
				{$incoming/*[not(self::Auth or self::AccountNumber)]}
			</OnlineBanking>
	else
		let $pin-raw := normalize-space(string($incoming/Auth/PIN))
		(: Leer oder nur Sternchen (Maske aus GET /detail) → hinterlegte PIN behalten. :)
		let $keep-pin := $pin-raw = '' or matches($pin-raw, '^\*+$')
		let $auth-type :=
			if (normalize-space(string($incoming/Auth/@type)) != '') then string($incoming/Auth/@type)
			else string($stored/Auth/@type)
		let $pin := if ($keep-pin) then string($stored/Auth/PIN) else $pin-raw
		let $user-id :=
			if (exists($incoming/Auth/UserID)) then string($incoming/Auth/UserID)
			else if (exists($incoming/Auth/BankUserID)) then string($incoming/Auth/BankUserID)
			else if (exists($stored/Auth/(UserID|BankUserID))) then string(($stored/Auth/UserID, $stored/Auth/BankUserID)[1])
			else banking:as-string(($legacy-detail/BankUserID, $legacy-detail/UserID)[1])
		let $customer-id :=
			if (exists($incoming/Auth/CustomerID)) then string($incoming/Auth/CustomerID)
			else if (exists($stored/Auth/CustomerID)) then string($stored/Auth/CustomerID)
			else banking:as-string($legacy-detail/CustomerID)
		let $account-number := local:merge-account-number($incoming, $stored, $legacy-detail)
		return
			<OnlineBanking>
				{$incoming/@*[not(name() = ('hbci-module', 'fints-account'))]}
				<Auth type="{$auth-type}">
					<UserID>{$user-id}</UserID>
					<CustomerID>{$customer-id}</CustomerID>
					<PIN>{$pin}</PIN>
				</Auth>
				{
					if ($account-number != '') then <AccountNumber>{$account-number}</AccountNumber> else ()
				}
				{$incoming/*[not(self::Auth or self::AccountNumber)]}
				{
					if (empty($incoming/Parameters) and exists($stored/Parameters)) then $stored/Parameters else ()
				}
			</OnlineBanking>
};

declare function local:valid-bank-kto($kto as xs:string) as xs:boolean {
	matches($kto, '^[A-Za-z0-9]{5,15}$')
};

declare function banking:storeBankAccount ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account-id as xs:string, $bank-account) {
	let $schema := doc('/db/apps/docman/resources/Bank.xsd')
	let $stored := collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]
	let $root := if ($bank-account/self::BankAccount) then $bank-account else $bank-account/BankAccount
	let $incoming := $root/BankAccountDetail
	(: Legacy BankUserID/CustomerID unter Detail → Auth; nicht mehr im Schema unter Detail. :)
	let $online := local:mergeOnlineBanking($incoming/OnlineBanking, $stored/BankAccountDetail/OnlineBanking, $incoming)
	(: Aktives Online-Banking: Hostname + AccountNumber Pflicht; bei enabled=false Config ohne Pflichtfelder erlaubt. :)
	let $_online-check :=
		if (empty($online) or string($online/@enabled) = 'false') then ()
		else if (normalize-space(string($online/Hostname)) = '') then
			error(xs:QName('docman:OnlineBankingIncomplete'), 'Online-Banking ist aktiv: Hostname fehlt.')
		else if (normalize-space(string($online/AccountNumber)) = '') then
			error(xs:QName('docman:OnlineBankingIncomplete'), 'Online-Banking ist aktiv: FinTS-Kontonummer (AccountNumber) fehlt.')
		else ()
	let $detail :=
		<BankAccountDetail>
			{$incoming/@*}
			{$incoming/*[not(self::OnlineBanking or self::Notes or self::BankUserID or self::CustomerID or self::UserID)]}
			{$online}
			{
				if (exists($incoming/Notes)) then $incoming/Notes
				else if (exists($stored/BankAccountDetail/Notes)) then $stored/BankAccountDetail/Notes
				else <Notes/>
			}
		</BankAccountDetail>
	(: Connection-Save darf ohne Accountings kommen; für Schema und Persistenz Bestand übernehmen. :)
	let $accountings :=
		if (exists($root/Accountings)) then $root/Accountings
		else if (exists($stored/Accountings)) then $stored/Accountings
		else <Accountings saldoInitAmount="0"/>
	let $candidate :=
		<BankAccount kto="{$bank-account-id}">
			{$detail}
			{$accountings}
		</BankAccount>
	return
		if (empty($stored)) then
			error(xs:QName('docman:BankMissing'), concat('Bank account ', $bank-account-id, ' does not exist.'))
		else if (not(validation:jaxv($candidate, $schema))) then
			error(xs:QName('docman:NotSchemaConform'),'The bank account can not be saved, as it is not schema conform.', validation:jaxv-report($candidate, $schema))
		else
			let $update := update replace $stored/BankAccountDetail with $detail
			let $update :=
				if (exists($root/Accountings) and exists($root/Accountings/Accounting)) then
					update replace $stored/Accountings with $root/Accountings
				else
					()
			let $payID := for $accounting in collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]/Accountings/Accounting[@id='PAYxxx']
				return
					update value $accounting/@id with "PAY"||util:uuid()
			return
				<BankAccount kto="{$bank-account-id}">
				</BankAccount>
};

(: Neues Bankkonto als bank-account_{kto}.dm.xml anlegen. :)
declare function banking:createBankAccount ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account) {
	let $schema := doc('/db/apps/docman/resources/Bank.xsd')
	let $root := if ($bank-account/self::BankAccount) then $bank-account else $bank-account/BankAccount
	let $kto := normalize-space(string(($root/@kto, '')[1]))
	let $col := $home-data || '/' || $tenant || '/' || $year
	let $nick := normalize-space(string($root/BankAccountDetail/AccountNick))
	let $name := normalize-space(string($root/BankAccountDetail/AccountName))
	let $bank := normalize-space(string($root/BankAccountDetail/BankName))
	let $label := if ($nick != '') then $nick else if ($name != '') then $name else $kto
	let $currency :=
		let $raw := normalize-space(string($root/BankAccountDetail/CurrencyUnit))
		return if ($raw != '') then $raw else 'EUR'
	let $candidate :=
		<BankAccount kto="{$kto}">
			<BankAccountDetail>
				<BankName>{if ($bank != '') then $bank else $label}</BankName>
				<AccountName>{if ($name != '') then $name else $label}</AccountName>
				<AccountNick>{if ($nick != '') then $nick else $label}</AccountNick>
				<KTNR>{normalize-space(string($root/BankAccountDetail/KTNR))}</KTNR>
				<BLZ>{normalize-space(string($root/BankAccountDetail/BLZ))}</BLZ>
				<IBAN>{normalize-space(string($root/BankAccountDetail/IBAN))}</IBAN>
				<BIC>{normalize-space(string($root/BankAccountDetail/BIC))}</BIC>
				<CurrencyUnit>{$currency}</CurrencyUnit>
				<Notes>{string($root/BankAccountDetail/Notes)}</Notes>
			</BankAccountDetail>
			<Accountings saldoInitAmount="0"/>
		</BankAccount>
	return
		if (not(local:valid-bank-kto($kto))) then
			error(xs:QName('docman:BankInvalid'), concat('Ungültige Konto-ID: ', $kto))
		else if (not(xmldb:collection-available($col))) then
			error(xs:QName('docman:YearMissing'), concat('Jahr fehlt: ', $year))
		else if (exists(collection($col)/BankAccount[@kto=$kto])) then
			error(xs:QName('docman:BankExists'), concat('Bankkonto existiert bereits: ', $kto))
		else if (not(validation:jaxv($candidate, $schema))) then
			error(xs:QName('docman:NotSchemaConform'), 'Bankkonto ist nicht schema-konform.', validation:jaxv-report($candidate, $schema))
		else
			let $store := xmldb:store($col, concat('bank-account_', $kto, '.dm.xml'), $candidate)
			return banking:getBankAccountDetail($home-data, $tenant, $kto, $year)
};

declare function banking:deleteBankAccount ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account-id as xs:string) {
	let $kto := normalize-space($bank-account-id)
	let $stored := collection($home-data || '/' || $tenant || '/' || $year)/BankAccount[@kto=$kto]
	return
		if (empty($stored)) then
			error(xs:QName('docman:BankMissing'), concat('Bankkonto fehlt: ', $kto))
		else if (exists($stored/Accountings/Accounting)) then
			error(xs:QName('docman:BankNotEmpty'), concat('Bankkonto hat noch Bewegungen und kann nicht gelöscht werden: ', $kto))
		else
			let $removed := xmldb:remove(util:collection-name($stored), util:document-name($stored))
			return <deleted kto="{$kto}" year="{$year}" tenant="{$tenant}"/>
};


declare function banking:storeAccountings ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account-id as xs:string, $accountings) {
	let $schema := doc('/db/apps/docman/resources/Bank.xsd')
	return
		if (not(validation:jaxv($accountings, $schema))) then
			error(xs:QName('docman:NotSchemaConform'),'The bank accountings can not be saved, as it is not schema conform.', validation:jaxv-report($accountings, $schema))
		else
			let $update := update replace collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]/Accountings with $accountings
			let $payID := for $accounting in collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]/Accountings/Accounting[@id='PAYxxx']
				return
					update value $accounting/@id with "PAY"||util:uuid()
			return
				<Accountings kto="{$bank-account-id}">
				</Accountings>
};

(: Setzt nur Accounting/@budgetCategory – ohne Full-Rewrite der Accountings-Tabelle. :)
declare function banking:setAccountingBudgetCategory (
	$home-data as xs:string,
	$tenant as xs:string,
	$year as xs:integer,
	$bank-account-id as xs:string,
	$accounting-id as xs:string,
	$category-id as xs:string
) {
	let $node := collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto=$bank-account-id]/Accountings/Accounting[@id=$accounting-id]
	return
		if (empty($node)) then
			error(xs:QName('docman:AccountingMissing'), concat('Accounting ', $accounting-id, ' not found on bank ', $bank-account-id, '.'))
		else
			let $update :=
				if (exists($node/@budgetCategory)) then
					update value $node/@budgetCategory with $category-id
				else
					update insert attribute budgetCategory { $category-id } into $node
			return
				<BudgetCategory id="{$category-id}" kto="{$bank-account-id}" accounting="{$accounting-id}"/>
};



(:
	is been used by periodic-payments.xqy
:)
declare function banking:getPeriodicPaymentList ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account-id as xs:string) {
	let $collection := $home-data||'/'||$tenant||'/'||$year
	let $Accountings := account:accounts($home-data, $tenant, $year)[PeriodicPayments/PeriodicPayment]
	let $bank-account := collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto eq $bank-account-id]
	for $PeriodicPayment in $Accountings/PeriodicPayments/PeriodicPayment
	return
		<PeriodicPayments>
			<PeriodicPayment>
				{$PeriodicPayment/@*}
				{$PeriodicPayment/node()}
				<RegardingAccount>
					{$PeriodicPayment/../../@*}
					{$PeriodicPayment/../../Name}
					{$PeriodicPayment/../../Notes}
				</RegardingAccount>
			</PeriodicPayment>
		</PeriodicPayments>
};


(:
	Create a list of all available periodic payments (from accounts.dm.xml of given year).
	$date: if given, then the given date should be used to filter only acive payment periods.
:)
declare function banking:getPeriodicPayments ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $date as xs:date?) {
	let $collection := $home-data||'/'||$tenant||'/'||$year
	let $Accountings := account:accounts($home-data, $tenant, $year)[PeriodicPayments/PeriodicPayment]
	for $PeriodicPayment in $Accountings/PeriodicPayments/PeriodicPayment
	return
		if ($date) then
			let $from := $PeriodicPayment/Period/@valid-from
			let $till := $PeriodicPayment/Period/@valid-till
			return
				if ($from castable as xs:date and xs:date($from) <= $date
					and (not($till castable as xs:date) or xs:date($till) >= $date)) then
					$PeriodicPayment
				else
					()
		else
			$PeriodicPayment
};

declare function banking:payment-rule-matches($rule as element(PaymentRule), $Movement as element()) as xs:boolean {
	let $text := normalize-space(string($rule))
	let $details := string-join($Movement/PaymentDetails/PaymentDetail | $Movement/PaymentDetail | $Movement/Usage, '')
	let $iban := normalize-space(string(($Movement/IBAN, $Movement/Counterpart/IBAN)[1]))
	return
		if ($text = '') then
			false()
		else if ($rule/@type = ('SEPA_DIRECT-DEBIT_IBAN', 'SEPA_CREDIT-TRANSFER_IBAN')) then
			upper-case(replace($iban, '\s', '')) = upper-case(replace($text, '\s', ''))
		else if ($rule/@type = 'SEPA_DIRECT-DEBIT_CREDITOR-ID') then
			contains(upper-case(string(($Movement/CreditorID, $Movement/Mandate/CreditorID, '')[1])), upper-case($text))
		else if ($rule/@type = 'SEPA_PAYMENT-DETAILS_REGEX') then
			matches($details, $text)
		else if ($rule/@type = 'PAYER_BANK-ACCOUNT_CONCERNED') then
			true()
		else
			contains(upper-case($details), upper-case($text))
};

(:
	Pflichtregeln (@use fehlt oder 'required') müssen alle greifen; Wahlregeln (@use='optional') nur,
	wenn es keine Pflichtregel gibt – dann genügt eine.
:)
declare function banking:payment-rules-match($rules as element(PaymentRule)*, $Movement as element()) as xs:boolean {
	let $required := $rules[not(@use = 'optional')]
	return
		exists($rules)
		and (every $rule in $required satisfies banking:payment-rule-matches($rule, $Movement))
		and (exists($required) or exists($rules[banking:payment-rule-matches(., $Movement)]))
};

declare function banking:amount-in-range($PeriodicPayment as element(PeriodicPayment), $amount as xs:double) as xs:boolean {
	let $min := $PeriodicPayment/Period/@amount-min
	let $max := $PeriodicPayment/Period/@amount-max
	let $exact := $PeriodicPayment/DocumentTemplate/TotalAmount/@value
	return
		if ($min castable as xs:double or $max castable as xs:double) then
			(not($min castable as xs:double) or $amount ge xs:double($min))
			and (not($max castable as xs:double) or $amount le xs:double($max))
		else if ($exact castable as xs:double) then
			$amount eq xs:double($exact)
		else
			true()
};

(:
	is been used by banking:createPeriodicPayments, banking_periodic-payment.xqy, banking_create-periodics.xqy, automatic_periodic-payments.xqy
:)
declare function banking:getPeriodicPayment ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account-id as xs:string, $payment-id as xs:string) {
	let $collection := $home-data||'/'||$tenant||'/'||$year
	let $bank-account := collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto eq $bank-account-id]
	let $Movement := $bank-account/Accountings/Accounting[@id=$payment-id]
	let $PeriodicPayments := banking:getPeriodicPayments($home-data, $tenant, $year, ())
	let $amount-node := ($Movement/Amount[@type='DEBIT'], $Movement/Amount[@type='CREDIT'], $Movement/Amount)[1]
	let $amount := if ($amount-node castable as xs:double) then abs(xs:double($amount-node)) else 0
	for $PeriodicPayment in $PeriodicPayments
	let $rules := $PeriodicPayment/PaymentRules/PaymentRule
	let $legacy-iban := $PeriodicPayment/PaymentOptions/PaymentOption/IBAN
	let $matched :=
		if (exists($rules)) then
			banking:payment-rules-match($rules, $Movement)
		else if (exists($legacy-iban)) then
			upper-case(replace(string(($Movement/IBAN)[1]), '\s', '')) = upper-case(replace(string($legacy-iban[1]), '\s', ''))
		else
			false()
	where $matched
	return
		if (exists($PeriodicPayment/DocumentTemplate/TotalAmount/@unit)
			and normalize-space(string($Movement/CurrencyUnit)) != ''
			and not(string($Movement/CurrencyUnit) = string($PeriodicPayment/DocumentTemplate/TotalAmount/@unit))) then
			<error>The Payment Unit '{$Movement/CurrencyUnit/text()}' does not match with '{$PeriodicPayment/DocumentTemplate/TotalAmount/@unit/data()}'</error>
		else if (not(banking:amount-in-range($PeriodicPayment, $amount))) then
			<error>The Payment Amount '{$amount}' is outside cost range / expected amount for '{$PeriodicPayment/Name/text()}'</error>
		else if ($PeriodicPayment/Period/@valid-from castable as xs:date and not((xs:date($PeriodicPayment/Period/@valid-from) le xs:date($Movement/ValueDate)))) then
			<error>Template is future (valid from '{$PeriodicPayment/Period/@valid-from/data()}'</error>
		else if ($PeriodicPayment/Period/@valid-till castable as xs:date and not((xs:date($PeriodicPayment/Period/@valid-till) ge xs:date($Movement/ValueDate)))) then
			<error>Template is outdated (valid till '{$PeriodicPayment/Period/@valid-till/data()}'</error>
		else
			let $binder := format-date($Movement/ValueDate,'[M00]')
			let $document-filename := concat($Movement/ValueDate,'_Dauerbezug_(',$PeriodicPayment/../../@id/data(),')_(',replace(translate($PeriodicPayment/DocumentTemplate/RefID,' ','_'),'[^A-Za-z0-9_\-]','-'),')_(',replace(translate($PeriodicPayment/DocumentTemplate/TransactionID,' ','_'),'[^A-Za-z0-9_\-]','-'),')_PeriodicPayment')
			let $amount := $Movement/Amount[@type='DEBIT']
			return
			<Process id="PRO{util:uuid()}" name="{$document-filename}" binder="{substring($Movement/ValueDate,6,2)}" date="{$Movement/ValueDate}" user="automate" created="{current-dateTime()}">
				<Section/>
				<TotalAmount value="{$amount}"/>
				<Tasks>
					<InvoiceInTask type="invoice-in" id="ACC{util:uuid()}" date="{$Movement/ValueDate}" created="{current-dateTime()}" isMaster="true" user="" isStorno="false">
						<Notes>{$PeriodicPayment/DocumentTemplate/Notes/text()}</Notes>
						<Files>
							<File src="/{$tenant}/{$year}/banking/{$bank-account-id}/{$Movement/@id/data()}/periodic-payment.pdf" fileName="{$document-filename}" fileExtension=".pdf" uploadName="/{$tenant}/{$year}/banking/{$bank-account-id}/{$Movement/@id/data()}/periodic-payment.pdf" mimeType="application/pdf" type="doc-periodic-payment" doctype="digital" archived="false"/>
							<!-- uploadSrc="/{$tenant}/{$year}/banking/{$bank-account-id}/{$Movement/@id/data()}/periodic-payment.pdf" -->
						</Files>
						<Bookings/>
						<Amount value="{$amount}"/>
						<Owner>{$PeriodicPayment/../../@kto/data()}</Owner>
						<RefID>{$PeriodicPayment/DocumentTemplate/RefID/text()}</RefID>
						<TransactionID>{$PeriodicPayment/DocumentTemplate/TransactionID/text()}</TransactionID>
						<Description>Dauerauftrag: {$PeriodicPayment/DocumentTemplate/Description/text()}</Description>
					</InvoiceInTask>
					<CommodityTask type="invoice-in" id="ACC{util:uuid()}" date="{$Movement/ValueDate}" created="{current-dateTime()}" isMaster="false" user="automate" isStorno="false">
						<Notes/>
						<Files/>
						<Bookings>
							<Booking date="{$Movement/ValueDate}" quality="5" amountValue="{$amount * -1.0}" amountUnit="{$Movement/CurrencyUnit/data()}" credit="{$PeriodicPayment/DocumentTemplate/Other/@kto/data()}" debit="{$PeriodicPayment/../../@kto/data()}" taxKey="1" taxAmount="0" refID="{$PeriodicPayment/DocumentTemplate/RefID/text()}" description="{$PeriodicPayment/DocumentTemplate/Description/text()}"/>
						</Bookings>
						<Amount value="{$amount}" unit="{$Movement/CurrencyUnit/data()}"/>
						<!-- {$PeriodicPayment/DocumentTemplate/Tax/text()} -->
						<Tax key="L+X-0" region="inland" type="GOODS"/>
						<Other>{$PeriodicPayment/DocumentTemplate/Other/@kto/data()}</Other>
						<Description>{$PeriodicPayment/DocumentTemplate/Description/text()}</Description>
					</CommodityTask>
					<PaymentTask type="invoice-in" id="ACC{util:uuid()}" date="{$Movement/ValueDate}" created="{current-dateTime()}" isMaster="false" user="automate" isStorno="false">
						<Notes/>
						<Files>
							<File src="/{$tenant}/{$year}/banking/{$bank-account-id}/{$Movement/@id}.pdf" fileName="{$Movement/@id}" fileExtension=".pdf" uploadName="/{$tenant}/{$year}/banking/{$bank-account-id}/{$Movement/@id}.pdf" mimeType="application/pdf" type="doc-payment-bank" doctype="digital" archived="false"/>
						</Files>
						<Bookings>
							<Booking date="{$Movement/ValueDate/text()}" quality="5" amountValue="{$amount * -1.0}" amountUnit="{$Movement/CurrencyUnit/text()}" credit="{$PeriodicPayment/../../@kto/data()}" debit="1800" taxKey="1" taxAmount="0" refID="{$Movement/@id/data()}" description="Dauerbezug: {$Movement/PaymentDetails/PaymentDetail/text()}"/>
							</Bookings>
						<Amount value="{$amount}" unit="{$Movement/CurrencyUnit/text()}"/>
						<RefID>{$Movement/@id/data()}</RefID>
						<Description>Dauerbezug: {$Movement/PaymentDetails/PaymentDetail/text()} via {$Movement/IBAN/text()}</Description>
						<Trigger/>									
					</PaymentTask>
				</Tasks>
				<Notes/>
			</Process>
};

declare function banking:transferViaFinTS ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account-id as xs:string, $RecipientCountry as xs:string, $RecipientBic as xs:string, $RecipientIban as xs:string, $RecipientName as xs:string, $Date as xs:date, $CurrencyAmount as xs:double, $CurrencyUnit as xs:string, $UsageText as xs:string) {
	let $bank-account := (collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto eq $bank-account-id])[1]
	let $_ := banking:require-online-enabled($bank-account)
	let $_ := banking:require-procedure($bank-account, 'HKCCS', 'SEPA-Überweisung')
	let $detail := $bank-account/BankAccountDetail
	let $online := $detail/OnlineBanking
	let $bank-user-id := banking:as-string((
		$online/Auth/UserID[normalize-space(.) != ''],
		$online/Auth/BankUserID[normalize-space(.) != ''],
		$detail/BankUserID[normalize-space(.) != ''],
		$detail/UserID[normalize-space(.) != '']
	)[1])
	let $customer-id := banking:as-string((
		$online/Auth/CustomerID[normalize-space(.) != ''],
		$detail/CustomerID[normalize-space(.) != '']
	)[1])
	let $account-key-id :=
		if (normalize-space($customer-id) != '') then $customer-id
		else if (normalize-space($bank-user-id) != '') then $bank-user-id
		else $bank-account-id
	let $account-key := $account-key-id || '_' || $bank-account-id
	let $passport := banking:passport-path($bank-account, $account-key-id)
	let $secret := banking:passport-secret($bank-account)
	let $authHeader := "Basic " || util:base64-encode('bix-accounting'||':'||'bix-acc')
	let $blz-raw := banking:as-string($detail/BLZ)
	let $bank-statement-init := banking:hbci-initialize(
		$account-key,
		if (banking:as-string($online/Port) castable as xs:integer) then xs:integer(banking:as-string($online/Port)) else 443,
		if ($blz-raw castable as xs:long) then xs:long($blz-raw) else 0,
		banking:as-string($detail/BIC),
		banking:as-string($detail/IBAN),
		banking:fints-account-number($bank-account),
		$bank-user-id,
		$customer-id,
		$secret,
		if (normalize-space(string($online/Auth/@type)) castable as xs:integer) then xs:integer(string($online/Auth/@type)) else 901,
		banking:as-string($online/Auth/PIN),
		banking:as-string($online/MessageIn/@url),
		banking:as-string($online/MessageOut/@url),
		$authHeader,
		$passport,
		"interactive"
	)
	let $init-text := banking:as-string($bank-statement-init)
	return
		if (contains($init-text, 'SCA_REQUIRED')) then
			let $closed := try { hbci4java:close($account-key) } catch * { () }
			return
				<result sca="true">
					<error code="SCA_REQUIRED">{$init-text}</error>
					<passport>{$passport}</passport>
				</result>
		else
			let $bank-statement-bankTransfer := banking:hbci-arange-bank-transfer($account-key, $RecipientCountry, $RecipientBic, $RecipientIban, $RecipientName, $Date, $CurrencyAmount, $CurrencyUnit, $UsageText)
			let $transfer-text := banking:as-string($bank-statement-bankTransfer)
			let $bank-statement-close := try { hbci4java:close($account-key) } catch * { () }
			return
				<result sca="{contains($transfer-text, 'SCA_REQUIRED')}">
					<init>{$init-text}</init>
					<transfer>{$transfer-text}</transfer>
					<close>{banking:as-string($bank-statement-close)}</close>
					<passport>{$passport}</passport>
					{
						if (contains($transfer-text, 'SCA_REQUIRED')) then
							<error code="SCA_REQUIRED">{$transfer-text}</error>
						else ()
					}
				</result>
};

(: SEPA-Lastschrift (HKDSE / LastSEPA) :)
declare function banking:directDebitViaFinTS (
	$home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account-id as xs:string,
	$DebtorCountry as xs:string, $DebtorBic as xs:string, $DebtorIban as xs:string, $DebtorName as xs:string,
	$Date as xs:date, $CurrencyAmount as xs:double, $CurrencyUnit as xs:string, $UsageText as xs:string,
	$MandateId as xs:string, $MandateDate as xs:date, $CreditorId as xs:string
) {
	let $bank-account := (collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto eq $bank-account-id])[1]
	let $_ := banking:require-online-enabled($bank-account)
	let $_ := banking:require-procedure($bank-account, 'HKDSE', 'SEPA-Bankeinzug')
	let $detail := $bank-account/BankAccountDetail
	let $online := $detail/OnlineBanking
	let $bank-user-id := banking:as-string((
		$online/Auth/UserID[normalize-space(.) != ''],
		$online/Auth/BankUserID[normalize-space(.) != ''],
		$detail/BankUserID[normalize-space(.) != ''],
		$detail/UserID[normalize-space(.) != '']
	)[1])
	let $customer-id := banking:as-string((
		$online/Auth/CustomerID[normalize-space(.) != ''],
		$detail/CustomerID[normalize-space(.) != '']
	)[1])
	let $account-key-id :=
		if (normalize-space($customer-id) != '') then $customer-id
		else if (normalize-space($bank-user-id) != '') then $bank-user-id
		else $bank-account-id
	let $account-key := $account-key-id || '_' || $bank-account-id
	let $passport := banking:passport-path($bank-account, $account-key-id)
	let $secret := banking:passport-secret($bank-account)
	let $authHeader := "Basic " || util:base64-encode('bix-accounting'||':'||'bix-acc')
	let $blz-raw := banking:as-string($detail/BLZ)
	let $init := banking:hbci-initialize(
		$account-key,
		if (banking:as-string($online/Port) castable as xs:integer) then xs:integer(banking:as-string($online/Port)) else 443,
		if ($blz-raw castable as xs:long) then xs:long($blz-raw) else 0,
		banking:as-string($detail/BIC),
		banking:as-string($detail/IBAN),
		banking:fints-account-number($bank-account),
		$bank-user-id,
		$customer-id,
		$secret,
		if (normalize-space(string($online/Auth/@type)) castable as xs:integer) then xs:integer(string($online/Auth/@type)) else 901,
		banking:as-string($online/Auth/PIN),
		banking:as-string($online/MessageIn/@url),
		banking:as-string($online/MessageOut/@url),
		$authHeader,
		$passport,
		"interactive"
	)
	let $init-text := banking:as-string($init)
	return
		if (contains($init-text, 'SCA_REQUIRED')) then
			let $closed := try { hbci4java:close($account-key) } catch * { () }
			return <result sca="true"><error code="SCA_REQUIRED">{$init-text}</error></result>
		else
			let $job := banking:hbci-arange-direct-debit($account-key, $DebtorCountry, $DebtorBic, $DebtorIban, $DebtorName, $Date, $CurrencyAmount, $CurrencyUnit, $UsageText, $MandateId, $MandateDate, $CreditorId)
			let $job-text := banking:as-string($job)
			let $closed := try { hbci4java:close($account-key) } catch * { () }
			return
				<result sca="{contains($job-text, 'SCA_REQUIRED')}">
					<init>{$init-text}</init>
					<transfer>{$job-text}</transfer>
					{ if (contains($job-text, 'SCA_REQUIRED')) then <error code="SCA_REQUIRED">{$job-text}</error> else () }
				</result>
};

(: Interner Übertrag HKCUM / UmbSEPA zwischen eigenen Konten derselben Bank :)
declare function banking:internalTransferViaFinTS (
	$home-data as xs:string, $tenant as xs:string, $year as xs:integer,
	$source-kto as xs:string, $dest-kto as xs:string,
	$Date as xs:date, $CurrencyAmount as xs:double, $CurrencyUnit as xs:string, $UsageText as xs:string
) {
	let $source := (collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto eq $source-kto])[1]
	let $dest := (collection($home-data||'/'||$tenant||'/'||$year)/BankAccount[@kto eq $dest-kto])[1]
	let $_ := banking:require-online-enabled($source)
	let $_ := banking:require-procedure($source, 'HKCUM', 'Interner Kontoübertrag')
	let $detail := $source/BankAccountDetail
	let $online := $detail/OnlineBanking
	let $dest-detail := $dest/BankAccountDetail
	let $bank-user-id := banking:as-string((
		$online/Auth/UserID[normalize-space(.) != ''],
		$online/Auth/BankUserID[normalize-space(.) != ''],
		$detail/BankUserID[normalize-space(.) != ''],
		$detail/UserID[normalize-space(.) != '']
	)[1])
	let $customer-id := banking:as-string((
		$online/Auth/CustomerID[normalize-space(.) != ''],
		$detail/CustomerID[normalize-space(.) != '']
	)[1])
	let $account-key-id :=
		if (normalize-space($customer-id) != '') then $customer-id
		else if (normalize-space($bank-user-id) != '') then $bank-user-id
		else $source-kto
	let $account-key := $account-key-id || '_' || $source-kto
	let $passport := banking:passport-path($source, $account-key-id)
	let $secret := banking:passport-secret($source)
	let $authHeader := "Basic " || util:base64-encode('bix-accounting'||':'||'bix-acc')
	let $blz-raw := banking:as-string($detail/BLZ)
	let $init := banking:hbci-initialize(
		$account-key,
		if (banking:as-string($online/Port) castable as xs:integer) then xs:integer(banking:as-string($online/Port)) else 443,
		if ($blz-raw castable as xs:long) then xs:long($blz-raw) else 0,
		banking:as-string($detail/BIC),
		banking:as-string($detail/IBAN),
		banking:fints-account-number($source),
		$bank-user-id,
		$customer-id,
		$secret,
		if (normalize-space(string($online/Auth/@type)) castable as xs:integer) then xs:integer(string($online/Auth/@type)) else 901,
		banking:as-string($online/Auth/PIN),
		banking:as-string($online/MessageIn/@url),
		banking:as-string($online/MessageOut/@url),
		$authHeader,
		$passport,
		"interactive"
	)
	let $init-text := banking:as-string($init)
	return
		if (contains($init-text, 'SCA_REQUIRED')) then
			let $closed := try { hbci4java:close($account-key) } catch * { () }
			return <result sca="true"><error code="SCA_REQUIRED">{$init-text}</error></result>
		else
			let $dest-iban := banking:as-string($dest-detail/IBAN)
			let $dest-bic := banking:as-string($dest-detail/BIC)
			let $dest-name := banking:as-string(($dest-detail/CustomerName, $dest-detail/AccountName, $dest-kto)[1])
			let $job := banking:hbci-arange-internal-transfer($account-key, 'DE', $dest-bic, $dest-iban, $dest-name, $Date, $CurrencyAmount, $CurrencyUnit, $UsageText)
			let $job-text := banking:as-string($job)
			let $closed := try { hbci4java:close($account-key) } catch * { () }
			return
				<result sca="{contains($job-text, 'SCA_REQUIRED')}">
					<init>{$init-text}</init>
					<transfer>{$job-text}</transfer>
					{ if (contains($job-text, 'SCA_REQUIRED')) then <error code="SCA_REQUIRED">{$job-text}</error> else () }
				</result>
};

declare function banking:createPeriodicPayments ($home-data as xs:string, $tenant as xs:string, $year as xs:integer, $bank-account-id as xs:string) {
	let $collection := $home-data||'/'||$tenant||'/'||$year
	let $Accountings := account:accounts($home-data, $tenant, $year)[PeriodicPayments/PeriodicPayment]
	let $PaymentList := collection($collection)/Document/Tasks/PaymentTask/RefID
	let $BankMovements := banking:listAccountings($home-data, $tenant, $bank-account-id, $year)
	return
	<result>
	{
		<PeriodicPayments>
		{
			for $PeriodicPayment in $Accountings/PeriodicPayments/PeriodicPayment
			return
				<PeriodicPayment name="{$PeriodicPayment/Name}" id="{$PeriodicPayment/../../@id}" kto="{$PeriodicPayment/../../@kto}" iban="{$PeriodicPayment/../../@iban}">
				{
					for $Movement in $BankMovements/Accountings/Accounting
					let $date := format-date($Movement/ValueDate,'[M00]')
					where $Movement[IBAN = $PeriodicPayment/PaymentOptions/PaymentOption/IBAN]
					where $Movement[not(@id = $PaymentList)]
					return
						try {
							let $document-data := banking:getPeriodicPayment($home-data, $tenant, $year, $bank-account-id, $Movement/@id)
							return
							if (not($document-data)) then
								<EmptyMatch/>
							else
								let $schema := doc('/db/apps/docman/resources/Process.xsd')
								return
								(
									<BankActivity a="{$Movement/PaymentDetails/PaymentDetail}" b="{$PeriodicPayment/PaymentOptions/PaymentOption/PaymentDetail}">
									{$Movement}
									</BankActivity>
								,
									if (not($document-data[name()='Process'])) then
										$document-data[name()!='Process']
									else 
										(
											$document-data[name()='Process']
										,
											if (not(validation:jaxv($document-data[name()='Process'], $schema))) then
												<error>The document can not be updated, as it is not schema conform. {validation:jaxv-report($document-data[name()='Process'], $schema)}</error>
											else
												document:createDocument($home-data, $tenant, $year, $document-data/@binder, $document-data/@name, $document-data[name()='Process'])
										)
								)
						}
						catch * {
							(
								<BankActivity>
								{$Movement}
								</BankActivity>
							,
								<NoMatch reason="{$err:description}"/>
							)
						}
				}
				</PeriodicPayment>
		}
		</PeriodicPayments>
	}
	</result>
};

(: 
: can be used for full bank account / for accountings, then no day-counter should be given 
: or just for one accounting, but than an day-couter has to be given
:)

declare function local:updateAccountingID($bank-iban as xs:string?, $day-counter as xs:integer?, $input as item()*) as item()* {
	for $node in $input
	return 
		typeswitch($node)
			case document-node() return 
				local:updateAccountingID($bank-iban, $day-counter, $node/node())

			case element() return
				element {name($node)} {  (: node-name($node) :)
					if (name($node) = 'Accounting') then 
						( $node/@*[name() != 'id'], attribute id { local:createAccountingID($bank-iban, $node, $day-counter) } )
					
					else 
						(: output each attribute in this element :)
						for $att in $node/@*
						return
							attribute {name($att)} {$att}
					
				,
					(: output all the sub-elements of this element recursively :)
					for $child at $pos in $node/node()
					return
						if (name($node) = 'Accountings') then
							let $dc := count($node/Accounting[position() le $pos and ValueDate = $child/ValueDate])
							return 
								local:updateAccountingID($bank-iban, $dc, $child)
								
						else
							local:updateAccountingID($bank-iban, $day-counter, $child)
				}

			case text() return
				$node
			(: otherwise pass it through. Used for comments, and PIs :)
			default return 
				$node
};



declare function local:createAccountingID($bank-iban as xs:string?, $accounting, $dayCounter as xs:integer) as xs:string {
	let $values := (
					$bank-iban
				,
					$accounting/SalesType/@code
				, 
					$accounting/ValueDate/text()
				,
					$accounting/Amount/text()
				,
					$accounting/@saldoAmount
				,
					$accounting/CurrencyUnit/text()
				,
					$accounting/CustomerRef[text()!='NONREF']/text()
				,
					$accounting/EndToEndRef[text()!='NOTPROVIDED']/text()
				,
					$accounting/MandantRef/text()
				,
					$accounting/CreditorID/text()
				,
					$accounting/Recipient/text()
				, 
					$accounting/IBAN/text()
				,
					$accounting/BIC/text()
				,
					normalize-space(string-join($accounting/PaymentDetails/PaymentDetail/text(),''))
				,
					$dayCounter
				)
	let $value := string-join($values,'|')
	return
		(: "DEBUG" || $value || " $dayCounter = '" || $dayCounter || "' hash=" || util:hash($value,"MD5",false()) :)
		"PAY" || util:hash($value,"MD5",false())
};

declare function banking:matchSuggestions(
	$home-data as xs:string,
	$tenant as xs:string,
	$year as xs:integer,
	$bank as xs:string?,
	$payment-id as xs:string?,
	$process-id as xs:string?,
	$days-before as xs:integer,
	$days-after as xs:integer
) as element(Suggestions) {
	let $_ := request:set-attribute('home-data', $home-data)
	let $_ := request:set-attribute('tenant', $tenant)
	let $_ := request:set-attribute('year', string($year))
	let $_ := request:set-attribute('bank', string(($bank, '')[1]))
	let $_ := request:set-attribute('payment-id', string(($payment-id, '')[1]))
	let $_ := request:set-attribute('process-id', string(($process-id, '')[1]))
	let $_ := request:set-attribute('days-before', string($days-before))
	let $_ := request:set-attribute('days-after', string($days-after))
	return util:eval(xs:anyURI('/db/apps/docman/modules/functions/match_suggestions.xqy'))
};

declare function banking:applyMatch(
	$home-data as xs:string,
	$tenant as xs:string,
	$year as xs:integer,
	$bank as xs:string,
	$payment-id as xs:string,
	$days-before as xs:integer,
	$days-after as xs:integer,
	$user as xs:string
) as element(Suggestions) {
	let $_ := request:set-attribute('home-data', $home-data)
	let $_ := request:set-attribute('tenant', $tenant)
	let $_ := request:set-attribute('year', string($year))
	let $_ := request:set-attribute('bank', $bank)
	let $_ := request:set-attribute('payment-id', $payment-id)
	let $_ := request:set-attribute('days-before', string($days-before))
	let $_ := request:set-attribute('days-after', string($days-after))
	let $_ := request:set-attribute('username', $user)
	return util:eval(xs:anyURI('/db/apps/docman/modules/functions/match_apply.xqy'))
};
