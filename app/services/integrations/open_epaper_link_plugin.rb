module Integrations
  # Etiquetas e-ink de gôndola (issues#317): um access point OpenEPaperLink com várias etiquetas. Ao contrário dos
  # outros da rede (um aparelho por integração), o inventário traz uma entrada por etiqueta lida do AP
  # (`Drivers::OpenEpaperLink`); varrer de novo não duplica e a etiqueta que sumiu do AP ganha `removed_at`.
  class OpenEpaperLinkPlugin < LanPlugin
    describe key: "open_epaper_link", title: "Etiquetas e-ink (OpenEPaperLink)", icon: "tag",
             description: "Etiquetas eletrônicas de prateleira pelo access point OpenEPaperLink na rede da loja: nome, preço e selo de promoção, e se a etiqueta já aplicou."
    texts en: { title: "E-ink labels (OpenEPaperLink)", description: "Electronic shelf labels through the OpenEPaperLink access point on the store network: name, price and sale badge, and whether the label has applied it." },
          es: { title: "Etiquetas e-ink (OpenEPaperLink)", description: "Etiquetas electrónicas de góndola por el access point OpenEPaperLink en la red de la tienda: nombre, precio y sello de promoción, y si la etiqueta ya lo aplicó." }
    port 80

    def self.inventory(integration) = Drivers::OpenEpaperLink.entries(integration)
    def self.refresh(integration) = Drivers.refresh(integration)
  end
end
