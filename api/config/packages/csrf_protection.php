<?php

declare(strict_types=1);

use Symfony\Component\DependencyInjection\Loader\Configurator\ContainerConfigurator;

// symfony/security-bundle 8.2 pulls symfony/security-csrf, whose recipe enables
// stateless CSRF for form login / logout / switch_user. None of these exist here:
// the API is session-less and authenticates with Bearer tokens only.
return static function (ContainerConfigurator $containerConfigurator): void {
    $containerConfigurator->extension('framework', [
        'csrf_protection' => false,
    ]);
};
