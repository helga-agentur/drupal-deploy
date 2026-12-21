<?php

declare(strict_types=1);

namespace Helga\Deploy\Composer;

use Composer\Script\Event;
use RuntimeException;
use Symfony\Component\Yaml\Yaml;
use Throwable;

/** Composer script for the project's post-install and post-update hooks. */
final class DrushAliases
{
    private const HEADER = "# Generated from deploy.yml by helga-agentur/drupal-deploy. Do not edit.\n";

    public static function generate(Event $event): void
    {
        try {
            $root = getcwd();
            if ($root === false) {
                throw new RuntimeException('Cannot determine the project root.');
            }
            $config = Yaml::parseFile($root . '/deploy.yml');
            $groups = self::aliases($config, $root);
            self::write($root, $groups);
        } catch (Throwable $error) {
            $event->getIO()->writeError('<warning>Drush aliases from deploy.yml could not be updated. '
                . $error->getMessage() . '</warning>');
        }
    }

    private static function aliases(array $config, string $root): array
    {
        $environments = $config['environments'] ?? null;
        if (!is_array($environments) || array_is_list($environments)) {
            throw new RuntimeException('Expected a map of environments.');
        }

        $groups = [];
        foreach ($environments as $env => $settings) {
            self::checkName($env);
            $local = $env === 'local';
            $sites = $settings['drupal'] ?? null;
            if (!is_array($sites) || !array_is_list($sites) || !$sites || ($local && count($settings) !== 1)) {
                throw new RuntimeException("Expected a list of Drupal websites in $env. Use only drupal under local.");
            }
            $docroot = self::path($settings, 'docroot', self::path($config, 'docroot', 'web'));
            foreach ($sites as $site) {
                if (!is_array($site) || ($local && array_diff(array_keys($site), ['name', 'url']))) {
                    throw new RuntimeException("Check the Drupal websites in $env. Local entries take only name and url.");
                }
                $name = 'self';
                if (array_key_exists('name', $site)) {
                    $name = $site['name'];
                    self::checkName($name);
                }
                if (isset($groups[$name][$env])) {
                    throw new RuntimeException("Give each Drupal website in $env a distinct name.");
                }
                if ($local) {
                    $alias = ['root' => "$root/$docroot"];
                } else {
                    $host = $site['host'] ?? null;
                    $user = $site['user'] ?? null;
                    if (!is_string($host) || !preg_match('/\A[A-Za-z0-9][A-Za-z0-9.-]*\z/', $host)
                        || !is_string($user) || !preg_match('/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/', $user)) {
                        throw new RuntimeException("Check the host and user for $name in $env.");
                    }
                    $path = self::path($site, 'path', 'web');
                    $alias = ['host' => $host, 'user' => $user, 'root' => "/home/$user/$path/$docroot"];
                }

                $url = $site['url'] ?? null;
                if ($local || $url !== null) {
                    if (!is_string($url) || !preg_match('~\Ahttps?://\S+\z~', $url)) {
                        throw new RuntimeException("Set a Drupal url for $name in $env.");
                    }
                    $alias['uri'] = $url;
                }
                $groups[$name][$env] = $alias;
            }
        }

        return $groups;
    }

    private static function checkName(mixed $name): void
    {
        if (!is_string($name) || !preg_match('/\A[A-Za-z0-9_-]+\z/', $name) || $name === 'self') {
            throw new RuntimeException('Use letters, digits, underscores or hyphens in alias names. Leave self unnamed.');
        }
    }

    private static function path(array $settings, string $key, string $default): string
    {
        $path = array_key_exists($key, $settings) ? $settings[$key] : $default;
        if (!is_string($path) || !preg_match('~\A[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*\z~', $path)
            || array_intersect(['.', '..'], explode('/', $path))) {
            throw new RuntimeException("Use a plain relative path for $key.");
        }

        return $path;
    }

    private static function write(string $root, array $groups): void
    {
        $dir = $root . '/drush/sites';
        if (is_link($root . '/drush') || is_link($dir) || (!is_dir($dir) && !mkdir($dir, 0777, true))) {
            throw new RuntimeException('Use a writable drush/sites directory without symlinks.');
        }

        // Detect conflicts before replacing anything. Keep stale files on any error.
        $files = [];
        foreach ($groups as $name => $aliases) {
            $file = "$dir/$name.site.yml";
            if (is_link($file) || (file_exists($file) && !self::generated($file))) {
                throw new RuntimeException("Refusing to replace drush/sites/$name.site.yml.");
            }
            $files[$file] = self::HEADER . Yaml::dump($aliases, 3, 2);
        }
        foreach ($files as $file => $contents) {
            if (is_file($file) && file_get_contents($file) === $contents) {
                continue;
            }
            $temp = tempnam($dir, '.alias-');
            if ($temp === false) {
                throw new RuntimeException("Cannot create a temporary file in $dir.");
            }
            try {
                if (file_put_contents($temp, $contents) !== strlen($contents) || !rename($temp, $file)) {
                    throw new RuntimeException("Cannot update $file.");
                }
            } finally {
                if (is_file($temp)) {
                    unlink($temp);
                }
            }
        }

        foreach (new \DirectoryIterator($dir) as $entry) {
            $file = $entry->getPathname();
            if (!isset($files[$file]) && str_ends_with($file, '.site.yml') && self::generated($file) && !unlink($file)) {
                throw new RuntimeException("Cannot remove stale $file.");
            }
        }
    }

    private static function generated(string $file): bool
    {
        return !is_link($file) && is_file($file)
            && file_get_contents($file, false, null, 0, strlen(self::HEADER)) === self::HEADER;
    }
}
