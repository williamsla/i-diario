class EntityConfiguration < ApplicationRecord
  acts_as_copy_target

  audited except: [:logo]

  include Audit

  attr_accessor :update_request_remote_ip, :update_user_id

  has_one :address, as: :source, inverse_of: :source

  accepts_nested_attributes_for :address, reject_if: :all_blank, allow_destroy: true

  validates :cnpj, mask: { with: "99.999.999/9999-99", message: :incorrect_format }, allow_blank: true
  validates :phone, format: { with: /\A\([0-9]{2}\)\ [0-9]{8,9}\z/i }, allow_blank: true
  validates :ibge_code,
            format: { with: /\A\d{7}\z/, message: :incorrect_format },
            allow_blank: true

  before_validation :normalize_ibge_code

  mount_uploader :logo, EntityLogoUploader

  after_update :create_logo_audit

  def normalize_ibge_code
    digits = ibge_code.to_s.gsub(/\D/, '')
    self.ibge_code = digits.presence
  end

  def self.current
    self.first.presence || new
  end

  def create_logo_audit
    return unless logo_changed?

    changed_logo = logo_was&.file ? File.basename(logo_was.file.path) : nil

    audits.create!(
      action: 'update',
      audited_changes: { 'logo': [changed_logo, logo.filename] },
      remote_address: update_request_remote_ip,
      user_id: update_user_id
    )
  end

  # Retorna um IO reutilizável do logo para relatórios Prawn/HexaPDF.
  # Evita baixar/abrir o arquivo em cada seção do diário.
  def logo_io_for_report
    identifier = logo_identifier_for_report
    return if identifier.blank?

    restore_logo_from_store!(identifier)

    io = ReportQueryCache.fetch([:entity_logo_io, id, identifier]) do
      require 'stringio' unless defined?(StringIO)

      data = read_logo_binary
      next if data.blank?

      data = data.dup.force_encoding(Encoding::ASCII_8BIT)
      StringIO.new(data).tap(&:binmode)
    end
    return if io.blank?

    io.rewind
    io
  rescue StandardError => error
    Rails.logger.error("Não conseguiu ler a logo da entidade: #{error.class}: #{error.message}")
    nil
  end

  private

  def logo_identifier_for_report
    self[:logo].presence || logo.try(:identifier).presence
  end

  # O cache da EntityConfiguration pode devolver o uploader sem o arquivo aberto.
  def restore_logo_from_store!(identifier)
    return if logo.file.present?

    logo.retrieve_from_store!(identifier)
  rescue StandardError
    nil
  end

  def read_logo_binary
    data = logo.read
    return data if data.present?

    path = logo.path.to_s
    return File.binread(path) if path.present? && File.file?(path)

    url = logo.url.to_s
    return if url.blank?

    if url =~ %r{\Ahttps?://}i
      require 'open-uri'
      open(url, 'rb', &:read)
    else
      public_path = Rails.root.join('public', url.sub(%r{\A/}, '').split('?').first)
      File.binread(public_path) if File.file?(public_path)
    end
  end
end
