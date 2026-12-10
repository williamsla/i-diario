class CreateMultipleContents
  attr_accessor :lessons_to_create, :base_content

  def initialize(lessons_to_create, base_content)
    @lessons_to_create = lessons_to_create
    @base_content = base_content
  end

  def call
    create_multiple
  rescue StandardError => exception
    Rails.logger.error("Falha ao copiar evidência do registro de conteúdo: #{exception.class} - #{exception.message}")
    record = base_content.try(:content_record)
    if record && record.errors.empty?
      record.errors.add(:base, :attachment_copy_failed)
    end
    false
  end

  private

  def create_multiple
    attachment_copies = snapshot_attachments(base_content.content_record)
    return false if base_content.content_record&.errors&.any?

    saved = true

    ActiveRecord::Base.transaction do
      lessons_to_create.each do |class_number|
        discipline_content = base_content.dup
        discipline_content.content_record = base_content.content_record.dup
        apply_attachment_copies(discipline_content.content_record, attachment_copies)
        discipline_content.class_number = class_number
        next if discipline_content.save

        saved = false
        copy_save_errors(discipline_content)
        raise ActiveRecord::Rollback
      end
    end

    saved
  end

  def snapshot_attachments(content_record)
    return [] if content_record.blank?

    content_record.content_record_attachments.reject(&:marked_for_destruction?).map do |attachment|
      file = attachment_file(attachment)
      bytes = read_attachment(file)
      if file.present? && bytes.nil?
        content_record.errors.add(:base, :attachment_copy_failed)
      end

      {
        description: attachment.description,
        filename: safe_filename(file),
        content_type: safe_content_type(file),
        bytes: bytes
      }
    end
  end

  def attachment_file(attachment)
    uploader = attachment.attachment
    return if uploader.blank?

    uploader.file
  rescue StandardError
    nil
  end

  def read_attachment(file)
    return if file.blank?

    file.rewind if file.respond_to?(:rewind)
    file.binmode if file.respond_to?(:binmode)
    bytes = file.read
    return if bytes.nil?

    bytes.force_encoding(Encoding::ASCII_8BIT)
    bytes
  rescue StandardError => exception
    Rails.logger.error("Falha ao ler evidência do registro de conteúdo: #{exception.class} - #{exception.message}")
    nil
  ensure
    file.rewind if file.respond_to?(:rewind)
  end

  def safe_filename(file)
    return if file.blank? || !file.respond_to?(:filename)

    name = File.basename(file.filename.to_s)
    name = name.gsub(/[^\w.\-+]/, '_')
    name.presence
  rescue StandardError
    nil
  end

  def safe_content_type(file)
    return if file.blank? || !file.respond_to?(:content_type)

    file.content_type.presence
  rescue StandardError
    nil
  end

  def copy_save_errors(discipline_content)
    copy_model_errors(discipline_content, base_content)
    source = discipline_content.content_record
    target = base_content.content_record
    return if source.blank? || target.blank?

    copy_model_errors(source, target)
    source.content_record_attachments.each do |item|
      item.errors.full_messages.each do |message|
        target.errors.add(:base, message)
      end
    end
  end

  def binary_present?(bytes)
    !bytes.nil? && bytes.bytesize.positive?
  end

  def copy_model_errors(source, target)
    source.errors.each do |attribute, message|
      target.errors.add(attribute, message)
    end
  end

  def apply_attachment_copies(content_record, copies)
    copies.each do |copy|
      clone = content_record.content_record_attachments.build(description: copy[:description])
      next unless binary_present?(copy[:bytes])

      io = StringIO.new(copy[:bytes])
      filename = copy[:filename].presence || 'anexo'
      io.define_singleton_method(:original_filename) { filename }
      io.define_singleton_method(:content_type) { copy[:content_type] } if copy[:content_type].present?
      clone.attachment = io
    end
  end
end
