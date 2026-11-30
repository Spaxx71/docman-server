xquery version "3.1";

(:
	FinTS/HBCI module setup — install newest hbci4java-*.xar from initialize/.
	REST: /api/(xml|json)/setup/hbci/module
:)

module namespace hbci-setup = "http://bintellix.com/docman/hbci-setup";

declare namespace file = "http://exist-db.org/xquery/file";
declare namespace expath = "http://expath.org/ns/pkg";

import module namespace apputil = "http://exist-db.org/xquery/apps" at "/db/apps/packageservice/modules/apputil.xql";

declare variable $hbci-setup:pkg as xs:string := "http://exist-db.org/library/hbci4java";
declare variable $hbci-setup:col as xs:string := "/db/apps/docman/initialize";

(: SemVer-ish sort key from hbci4java-1.2.3.xar :)
declare function hbci-setup:version-key($name as xs:string) as xs:string {
	let $raw := replace($name, "^hbci4java-(.+)\.xar$", "$1")
	let $parts := tokenize($raw, "[^0-9]+")[.]
	return string-join(
		for $p in $parts
		return format-number(xs:integer($p), "00000"),
		"."
	)
};

declare function hbci-setup:latest-xar() as xs:string? {
	let $names :=
		for $name in xmldb:get-child-resources($hbci-setup:col)
		where matches($name, "^hbci4java-.+\.xar$")
		order by hbci-setup:version-key($name) descending
		return $name
	return $names[1]
};

declare function hbci-setup:installed() as element()* {
	try {
		apputil:is-installed($hbci-setup:pkg, ())
	} catch * {
		()
	}
};

declare function hbci-setup:status() as element(HbciModule) {
	let $xar := hbci-setup:latest-xar()
	let $inst := hbci-setup:installed()
	let $ok := exists($inst[@name = $hbci-setup:pkg])
	return
		<HbciModule
			package="{$hbci-setup:pkg}"
			installed="{$ok}"
			latest-xar="{($xar, '')[1]}"
			xar-path="{if ($xar) then $hbci-setup:col || '/' || $xar else ''}">
			{$inst}
		</HbciModule>
};

declare function hbci-setup:reset-passports() as element()* {
	(
		for $file in file:directory-list("/tmp/", "passport*.dat")//file:file
		return
			<file name="{$file/@name}" area="tmp">{file:delete("/tmp/" || $file/@name)}</file>
		,
		let $home := system:get-exist-home() || "/docman-passports"
		return
			if (file:exists($home)) then
				for $file in file:directory-list($home, "passport*.dat")//file:file
				return
					<file name="{$file/@name}" area="docman-passports">{file:delete($home || "/" || $file/@name)}</file>
			else
				()
	)
};

declare function hbci-setup:uninstall() as element(result) {
	let $inst := hbci-setup:installed()
	let $steps :=
		if ($inst[@name = $hbci-setup:pkg]) then
			<uninstall>
				<undeploy>{try { repo:undeploy($hbci-setup:pkg) } catch * { $err:description }}</undeploy>
				<remove>{try { repo:remove($hbci-setup:pkg) } catch * { $err:description }}</remove>
			</uninstall>
		else
			<not-installed>{$hbci-setup:pkg}</not-installed>
	return
		<result>{hbci-setup:status()}{$steps}</result>
};

declare function hbci-setup:install($reset-passports as xs:boolean) as element(result) {
	let $xar := hbci-setup:latest-xar()
	let $passports :=
		if ($reset-passports) then
			<passport reset="true">{hbci-setup:reset-passports()}</passport>
		else
			<passport reset="false"><skipped reason="Passports are kept. Use resetPassports=true to delete."/></passport>
	return
		if (empty($xar)) then
			<result>
				{$passports}
				<error>Keine hbci4java-*.xar unter {$hbci-setup:col}</error>
				{hbci-setup:status()}
			</result>
		else
			let $inst := hbci-setup:installed()
			let $remove :=
				if ($inst[@name = $hbci-setup:pkg]) then
					<uninstall>
						<undeploy>{try { repo:undeploy($hbci-setup:pkg) } catch * { $err:description }}</undeploy>
						<remove>{try { repo:remove($hbci-setup:pkg) } catch * { $err:description }}</remove>
					</uninstall>
				else
					<not-installed>{$hbci-setup:pkg}</not-installed>
			let $path := $hbci-setup:col || "/" || $xar
			let $install :=
				try {
					<install xar="{$xar}">{repo:install-and-deploy-from-db($path)}</install>
				} catch * {
					<install xar="{$xar}" error="{$err:description}"/>
				}
			return
				<result>
					{$passports}
					<hbci4java>{$remove}{$install}</hbci4java>
					{hbci-setup:status()}
				</result>
};
