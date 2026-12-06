require 'rails_helper'

RSpec.describe ContentRecordAttachment, type: :model do
  describe 'associations' do
    it { is_expected.to belong_to(:content_record) }
  end

  describe 'validations' do
    subject(:attachment) { described_class.new }

    it 'permite descrição em branco e sem arquivo' do
      attachment.description = ''
      attachment.validate

      expect(attachment.errors[:description]).to be_blank
      expect(attachment.errors[:attachment]).to be_blank
      expect(attachment.description).to be_nil
    end

    it 'recusa descrição acima de 120 caracteres' do
      attachment.description = 'a' * (ContentRecordAttachment::DESCRIPTION_MAX_LENGTH + 1)

      expect(attachment).not_to be_valid
      expect(attachment.errors[:description]).to be_present
    end
  end
end
