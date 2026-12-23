<?php

declare(strict_types=1);

namespace App\Tests\Functional;

/**
 * Reads the refusal a tool answered with.
 *
 * Since API Platform 5.1 a client error raised while running a tool is a tool result flagged
 * `isError`, not a JSON-RPC error: the protocol call succeeded, the tool refused.
 */
trait AssertsMcpRefusalsTrait
{
    /**
     * @param array<array-key, mixed> $envelope
     */
    private function assertToolRefused(array $envelope): string
    {
        $json = json_encode($envelope, \JSON_THROW_ON_ERROR | \JSON_UNESCAPED_UNICODE);

        $result = $envelope['result'] ?? null;
        self::assertIsArray($result, $json);
        self::assertTrue($result['isError'] ?? null, $json);

        $content = $result['content'] ?? null;
        self::assertIsArray($content, $json);
        self::assertIsArray($content[0] ?? null, $json);

        $message = $content[0]['text'] ?? null;
        self::assertIsString($message, $json);

        return $message;
    }
}
