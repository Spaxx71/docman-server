xquery version "3.1";

(:
	Basis-Setup: Rechte, User/Gruppe, collection.xconf kopieren, RESTXQ registrieren.
	Ohne HBCI, Reindex, DI-Scheduler, Tenant-Walk.

	https://localhost:8443/exist/rest/db/apps/docman/initialize.xqy
	REST: POST /api/xml/initialize/docman
:)

declare namespace exist = "http://exist.sourceforge.net/NS/exist";
declare namespace request="http://exist-db.org/xquery/request";
declare namespace xmldb = "http://exist-db.org/xquery/xmldb";
declare namespace expath = "http://expath.org/ns/pkg";
declare namespace file = "http://exist-db.org/xquery/file";

import module namespace repair="http://exist-db.org/xquery/repo/repair"
	at "resource:org/exist/xquery/modules/expathrepo/repair.xql";

declare function local:list-collections($Collection as xs:string) as xs:string* {
	for $child in xmldb:get-child-collections($Collection)
	let $childCollection := concat($Collection, '/', $child)
	return
		if (xmldb:collection-available($childCollection)) then
			(local:list-collections($childCollection), $childCollection)
		else
			"Error: Collection " || $childCollection || " is listed but does not exist."
};

declare function local:ensure-collection($path as xs:string) as xs:string {
	if ($path = '' or $path = '/') then
		'/db'
	else if (xmldb:collection-available($path)) then
		$path
	else
		let $parent := replace($path, '/[^/]+$', '')
		let $name := replace($path, '^.*/', '')
		let $_ := local:ensure-collection(if ($parent = '') then '/db' else $parent)
		return
			if (xmldb:collection-available($path)) then
				$path
			else
				xmldb:create-collection(if ($parent = '') then '/db' else $parent, $name)
};

(: Index-Config aus initialize/ nach /db/system/config — ohne Reindex. :)
declare function local:deploy-index-config($root as xs:string) as element(IndexConfig) {
	let $src := $root || '/initialize/collection.xconf'
	let $target-col := '/db/system/config/db/apps/docman/data'
	let $target := $target-col || '/collection.xconf'
	return
		if (not(doc-available($src))) then
			<IndexConfig status="missing-source" source="{$src}" target="{$target}"/>
		else
			try {
				let $ensure := local:ensure-collection($target-col)
				let $stored := xmldb:store($target-col, 'collection.xconf', doc($src))
				return
					<IndexConfig status="stored" source="{$src}" target="{$stored}" available="{doc-available($target)}"/>
			} catch * {
				<IndexConfig status="error" source="{$src}" target="{$target}">{$err:description}</IndexConfig>
			}
};

declare function local:set-users($RootCollection as xs:string, $Owner as xs:string, $Group as xs:string) as node() {
	<collections>
	{
		for $Collection in (local:list-collections($RootCollection), xs:anyURI($RootCollection))
		where not(starts-with(string($Collection), $RootCollection || '/data'))
		return
			<collection>
			{ sm:chown ($Collection, $Owner) }
			{ sm:chgrp ($Collection, $Group) }
			{
				for $FileName in xmldb:get-child-resources($Collection)
				return (
					sm:chown (xs:anyURI($Collection||'/'||$FileName), $Owner)
					,
					sm:chgrp (xs:anyURI($Collection||'/'||$FileName), $Group)
				)
			}
			</collection>
	}
	</collections>
};

declare function local:set-rights($RootCollection as xs:string) as element(SetRights) {
	(: Basis-Rechte für App-Tree; /data nur Collection-Modus, kein Tenant-Walk. :)
	let $collections :=
		for $Collection in (local:list-collections($RootCollection), xs:anyURI($RootCollection))
		where not(starts-with(string($Collection), $RootCollection || '/data/'))
			or string($Collection) = $RootCollection || '/data'
		return $Collection
	let $results :=
		for $Collection in $collections
		return
			if (starts-with($Collection, 'Error:')) then
				<error>{$Collection}</error>
			else
				let $_collection :=
					if (matches($Collection, $RootCollection||'/modules$')) then
						sm:chmod($Collection, 'rwxr-xr-x')
					else if (matches($Collection, $RootCollection||'/modules/functions$')) then
						sm:chmod($Collection, 'rwxr-xr-x')
					else if (matches($Collection, $RootCollection||'/initialize$')) then
						sm:chmod($Collection, 'rwxr-xr-x')
					else if (starts-with($Collection, $RootCollection||'/data')) then
						sm:chmod($Collection, 'rwxrwx---')
					else
						sm:chmod(xs:anyURI($Collection), 'rwxrwx--x')
				let $WebUri := substring-after($Collection, $RootCollection)
				for $FileName in xmldb:get-child-resources($Collection)
				let $FileUri := xs:anyURI($Collection||'/'||$FileName)
				let $_clear := sm:clear-acl($FileUri)
				return
					if (matches($FileName, '__contents__.xml$')) then
						let $_ := xmldb:remove($Collection, $FileName)
						return ()
					else if (matches($FileName, '.DS_Store$')) then
						let $_ := xmldb:remove($Collection, $FileName)
						return ()
					else
						let $error :=
							if (matches($WebUri, '^$') and matches($FileName, '^controller.xql$')) then
								let $_ := sm:chmod($FileUri, 'rwxr-xr-x')
								return ()
							else if (matches($WebUri, '^$')) then
								if (matches($FileName, '^initialize\.xqy$')) then
									let $_ := sm:chmod($FileUri, 'rwsr-xr-x')
									return ()
								else if (matches($FileName, '\.(ico|txt)$')) then
									let $_ := sm:chmod($FileUri, 'rwxrwxr-x')
									return ()
								else if (matches($FileName, '\.(xml)$')) then
									let $_ := sm:chmod($FileUri, 'rwxrwxr-x')
									return ()
								else
									let $_ := sm:chmod($FileUri, 'rwxr-xr-x')
									return ()
							else if (matches($WebUri, '^/initialize') and matches($FileName, '^restxq-[a-z\-]+\.xqy$')) then
								let $_ := sm:chmod($FileUri, 'rwxrwx--x')
								return ()
							else if (matches($WebUri, '^/initialize') and matches($FileName, '^module_.*\.(xqm|xqy)$')) then
								let $_ := sm:chmod($FileUri, 'rwsr-xr-x')
								return ()
							else if (matches($WebUri, '^/initialize') and matches($FileName, '\.(xconf|xar)$')) then
								let $_ := sm:chmod($FileUri, 'rw-r-----')
								return ()
							else if (matches($WebUri, '^/initialize')) then
								let $_ := sm:chmod($FileUri, 'rwxr-xr-x')
								return ()
							else if (matches($WebUri, '^/modules') and matches($FileName, '^(restxq-email\.xqy|module_email\.xqm)$')) then
								let $_ := sm:chmod($FileUri, 'rwsrwxr-x')
								return ()
							else if (matches($WebUri, '^/modules') and matches($FileName, '^(module_document-intelligence\.xqm|document_intelligence_process\.xqy|document_intelligence_check\.xqy)$')) then
								let $_ := sm:chmod($FileUri, 'rwsr-xr-x')
								return ()
							else if (matches($WebUri, '^/modules') and matches($FileName, '^restxq-[a-z\-]+\.xqy$')) then
								let $_ := sm:chmod($FileUri, 'rwxrwx--x')
								return ()
							else if (matches($WebUri, '^/modules') and matches($FileName, '^module_[a-z\-]+\.xqm$')) then
								let $_ := sm:chmod($FileUri, 'rwxrwxr-x')
								return ()
							else if (matches($WebUri, '^/modules')) then
								let $_ := sm:chmod($FileUri, 'rwxrwx--x')
								return ()
							else if (matches($WebUri, '^/views')) then
								let $_ := sm:chmod($FileUri, 'rwxr-xr-x')
								return ()
							else if (matches($WebUri, '^/resources') or matches($WebUri, '^/recources')) then
								let $_ := sm:chmod($FileUri, 'rwxr-xr-x')
								return ()
							else if (matches($WebUri, '^/data')) then
								let $_ := sm:chmod($FileUri, 'rwxrw----')
								return ()
							else
								let $_ := sm:chmod($FileUri, 'rwxr-xr-x')
								return <error type="4" weburi="{$WebUri}" file="{$FileName}">File is not part of list!</error>
						return ($error, <file/>)
	let $errors := $results[self::error]
	let $files := count($results[self::file])
	let $collections-count := count($collections[not(starts-with(., 'Error:'))])
	return
		<SetRights collections="{$collections-count}" files="{$files}" errors="{count($errors)}">
			{$errors}
		</SetRights>
};

declare function local:register-restxq($col as xs:string) as element(RestXqModule)* {
	for $FileName in xmldb:get-child-resources($col)
	where starts-with($FileName, 'restxq-')
	return
		<RestXqModule name="{$col||'/'||$FileName}">
		{ exrest:register-module(xs:anyURI($col||'/'||$FileName)) }
		{ exrest:find-resource-functions(xs:anyURI($col||'/'||$FileName)) }
		</RestXqModule>
};

let $CurrentRootPath := replace(system:get-module-load-path(), '^(xmldb:exist://)?(embedded-eXist-server)?(.+)(general/functions)$','$3')
let $CurrentRoot := replace($CurrentRootPath,'/$','')

let $newGroup := if (sm:group-exists('docman')) then () else sm:create-group ('docman', 'The usergroup for the DocMan App')
let $newuser := if (sm:list-users() = 'bix-accounting') then () else sm:create-account('bix-accounting','bix-acc','docman',())
let $testGroup := if (sm:list-groups() = 'test') then () else sm:create-group('test')
let $demoGroup := if (sm:group-exists('demo')) then () else sm:create-group('demo', 'Demo tenant group')

let $repair := repair:repair($CurrentRoot)
let $FolderData := xmldb:create-collection($CurrentRoot, 'data')
let $FolderInit := local:ensure-collection($CurrentRoot || '/initialize')

let $resSetRights := local:set-rights($CurrentRoot)
let $userAccess := local:set-users($CurrentRoot||'/','admin','docman')

let $restXqModules := (
	local:register-restxq($CurrentRoot||'/modules'),
	local:register-restxq($CurrentRoot||'/initialize')
)

let $invalidRestXqModules := if (exrest:invalid-modules() != ()) then
		<error>Invalid RestXqModules: {exrest:invalid-modules()}</error>
	else
		()

let $index-config := local:deploy-index-config($CurrentRoot)

return
<result>
	{$index-config}
	<Environment>
		<CurrentRoot>{$CurrentRoot}</CurrentRoot>
		<ModuleLoadPath>{system:get-module-load-path()}</ModuleLoadPath>
		<RepoRoot>{repo:get-root()}</RepoRoot>
	</Environment>
	{$resSetRights}
	<RestXq>
		{$restXqModules}
		{$invalidRestXqModules}
		{exrest:invalid-modules()}
		<MissingDependencies>{exrest:missing-dependencies()}</MissingDependencies>
	</RestXq>
</result>
