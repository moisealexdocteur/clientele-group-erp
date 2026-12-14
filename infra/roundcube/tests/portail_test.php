<?php

/** Vérifie les deux raccourcis sans serveur ni identifiants. */
class rcube_plugin
{
    public $api;
    public $hooks = [];
    public $styles = [];

    public function __construct($api) { $this->api = $api; }
    public function add_hook($name, $callback) { $this->hooks[$name] = $callback; }
    public function include_stylesheet($name) { $this->styles[] = $name; }
}

class FauxApi
{
    public $conteneurs = [];
    public function add_content($html, $container) { $this->conteneurs[$container] = $html; }
}

require __DIR__ . '/../clientele_portail/clientele_portail.php';
$api = new FauxApi();
$plugin = new clientele_portail($api);
$plugin->init();
if (!isset($plugin->hooks['startup'])) { throw new RuntimeException('Hook manquant'); }
$args = ['task' => 'login'];
if ($plugin->ajouter_liens($args) !== $args) { throw new RuntimeException('Startup modifié'); }
foreach (['loginfooter', 'taskbar'] as $container) {
    $html = $api->conteneurs[$container] ?? '';
    foreach (['https://preprod.erp.clientelegroup.tech/', 'target="_blank"', 'rel="noopener noreferrer"', 'aria-label='] as $value) {
        if (!str_contains($html, $value)) { throw new RuntimeException('Lien incomplet : ' . $container); }
    }
    if (str_contains($html, '?') || str_contains($html, 'onclick=')) {
        throw new RuntimeException('Paramètre ou script inattendu');
    }
}
if ($plugin->styles !== ['clientele_portail.css']) { throw new RuntimeException('Feuille de style manquante'); }
echo "Raccourcis du webmail : OK\n";
