<?php

/** Raccourcis entre la messagerie et la préproduction de l'ERP. */
class clientele_portail extends rcube_plugin
{
    public $noajax = true;
    public $noframe = true;

    public function init()
    {
        $this->add_hook('startup', [$this, 'ajouter_liens']);
    }

    public function ajouter_liens($args)
    {
        $adresse = 'https://preprod.erp.clientelegroup.tech/';
        $attributs = ' href="' . $adresse . '" target="_blank" rel="noopener noreferrer"'
            . ' aria-label="Ouvrir l’ERP dans un nouvel onglet"';

        $this->api->add_content('<a class="clientele-erp-login"' . $attributs . '>Ouvrir l’ERP</a>', 'loginfooter');
        $this->api->add_content('<a class="clientele-erp-task"' . $attributs . ' title="Ouvrir l’ERP dans un nouvel onglet"><span class="inner">ERP</span></a>', 'taskbar');
        $this->include_stylesheet('clientele_portail.css');

        return $args;
    }
}
