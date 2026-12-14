<?php
// 1. Fix Locale::tryFromHttpAcceptLanguage() key/value bug and honor browser q-priority
$lp = '/aowow-src/includes/locale.class.php';
$ls = file_get_contents($lp);
$oldFn = <<<'PHP'
        foreach (self::cases() as $l)
            if ($l->validate() && array_intersect($available, $l->httpCode()))
                return $l;
PHP;
$newFn = <<<'PHP'
        foreach (array_keys($available) as $code)
            foreach (self::cases() as $l)
                if ($l->validate() && in_array($code, $l->httpCode(), true))
                    return $l;
PHP;
if (strpos($ls, $oldFn) === false) { fwrite(STDERR, "oldFn not found\n"); exit(1); }
file_put_contents($lp, str_replace($oldFn, $newFn, $ls));

// 2. Persist user locale choice in a long-lived cookie ('aowow_locale') across container restarts
$up = '/aowow-src/includes/user.class.php';
$us = file_get_contents($up);
$oldInit = <<<'PHP'
        if (isset($_SESSION['locale']) && $_SESSION['locale'] instanceof Locale)
            self::$preferedLoc = $_SESSION['locale']->validate() ?? Locale::getFallback();
        else if ($loc = Locale::tryFromHttpAcceptLanguage())
            self::$preferedLoc = $loc;
        else
            self::$preferedLoc = Locale::getFallback();
PHP;
$newInit = <<<'PHP'
        if (isset($_SESSION['locale']) && $_SESSION['locale'] instanceof Locale && ($loc = $_SESSION['locale']->validate()))
            self::$preferedLoc = $loc;
        else if (isset($_COOKIE['aowow_locale']) && ($loc = Locale::tryFromDomain((string)$_COOKIE['aowow_locale'])))
            self::$preferedLoc = $loc;
        else if ($loc = Locale::tryFromHttpAcceptLanguage())
            self::$preferedLoc = $loc;
        else
            self::$preferedLoc = Locale::getFallback();
PHP;
if (strpos($us, $oldInit) === false) { fwrite(STDERR, "oldInit not found\n"); exit(1); }
$us = str_replace($oldInit, $newInit, $us);

$oldSave = <<<'PHP'
        $_SESSION['user']    = self::$id;
        $_SESSION['locale']  = self::$preferedLoc;
PHP;
$newSave = <<<'PHP'
        $_SESSION['user']    = self::$id;
        $_SESSION['locale']  = self::$preferedLoc;
        if (!headers_sent() && ($_COOKIE['aowow_locale'] ?? '') !== self::$preferedLoc->domain())
            setcookie('aowow_locale', self::$preferedLoc->domain(), ['expires' => time() + 31536000, 'path' => '/', 'samesite' => 'Lax']);
PHP;
if (strpos($us, $oldSave) === false) { fwrite(STDERR, "oldSave not found\n"); exit(1); }
$us = str_replace($oldSave, $newSave, $us);
file_put_contents($up, $us);
echo "PATCH_APPLIED_OK\n";
