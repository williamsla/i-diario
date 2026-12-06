# frozen_string_literal: true

class ContentRecordAttachment < ApplicationRecord
  DESCRIPTION_MAX_LENGTH = 120

  audited associated_with: :content_record

  belongs_to :content_record

  mount_uploader :attachment, DocUploader

  delegate :filename, to: :attachment

  before_validation :normalize_description

  validates :description, length: { maximum: DESCRIPTION_MAX_LENGTH }, allow_blank: true

  private

  def normalize_description
    self.description = description.presence
  end
end
