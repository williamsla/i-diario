require 'rails_helper'

RSpec.describe TeachingPlan, type: :model do
  let!(:school_term_type) { create(:school_term_type) }

  let!(:school_term_type_step) { create(:school_term_type_step, school_term_type: school_term_type) }
  subject { build(
    :teaching_plan,
    school_term_type: school_term_type,
    school_term_type_step: school_term_type_step)
  }

  describe 'associations' do
    it { expect(subject).to belong_to(:unity) }
    it { expect(subject).to belong_to(:grade) }
  end

  describe '#unificado? / #semed?' do
    it 'returns true when persisted teacher_id is nil' do
      teaching_plan = create(:teaching_plan, teacher: nil)
      teaching_plan.reload

      expect(teaching_plan[:teacher_id]).to be_nil
      expect(teaching_plan.unificado?).to eq(true)
      expect(teaching_plan.semed?).to eq(true)
    end

    it 'returns false when teacher_id is present and creator is a teacher' do
      teacher = create(:teacher)
      teacher_user = create(:user, :with_user_role_teacher)
      teaching_plan = nil

      Audited.audit_class.as_user(teacher_user) do
        teaching_plan = create(:teaching_plan, teacher: teacher)
      end

      teaching_plan.reload
      expect(teaching_plan[:teacher_id]).to eq(teacher.id)
      expect(teaching_plan.unificado?).to eq(false)
    end

    it 'returns false when creator also has administrator role but current profile is teacher' do
      teacher = create(:teacher)
      teacher_user = create(:user, :with_user_role_teacher)
      create(:user_role, :administrator, user: teacher_user)
      teacher_user.reload
      teacher_role = teacher_user.user_roles.detect { |user_role|
        user_role.role.access_level == AccessLevel::TEACHER
      }
      teacher_user.update!(current_user_role: teacher_role)

      teaching_plan = nil
      Audited.audit_class.as_user(teacher_user) do
        teaching_plan = create(:teaching_plan, teacher: teacher)
      end

      teaching_plan.reload
      expect(teacher_user.has_administrator_access_level?).to eq(true)
      expect(teacher_user.administrator?).to eq(false)
      expect(teaching_plan[:teacher_id]).to eq(teacher.id)
      expect(teaching_plan.unificado?).to eq(false)
    end

    it 'returns true when creator current profile is administrator even with teacher_id present' do
      admin = create(:user, :with_user_role_administrator)
      teacher = create(:teacher)
      teaching_plan = nil

      Audited.audit_class.as_user(admin) do
        teaching_plan = create(:teaching_plan, teacher: teacher)
      end

      teaching_plan.reload
      expect(teaching_plan[:teacher_id]).to eq(teacher.id)
      expect(teaching_plan.created_by_administrator?).to eq(true)
      expect(teaching_plan.unificado?).to eq(true)
    end

    it 'returns true when creation audit has no user and teacher_id is present' do
      teacher = create(:teacher)
      teaching_plan = create(:teaching_plan, teacher: teacher)
      teaching_plan.audits.where(action: 'create').update_all(user_id: nil, user_type: nil)
      teaching_plan.reload

      expect(teaching_plan[:teacher_id]).to eq(teacher.id)
      expect(teaching_plan.unificado?).to eq(true)
    end

    it 'returns true when the unificado flag is marked even with a teacher' do
      teacher = create(:teacher)
      teacher_user = create(:user, :with_user_role_teacher)
      teaching_plan = nil

      Audited.audit_class.as_user(teacher_user) do
        teaching_plan = create(:teaching_plan, :unificado, teacher: teacher)
      end

      teaching_plan.reload
      expect(teaching_plan[:teacher_id]).to eq(teacher.id)
      expect(teaching_plan[:unificado]).to eq(true)
      expect(teaching_plan.unificado?).to eq(true)
      expect(teaching_plan.inferred_unificado?).to eq(false)
    end
  end

  describe 'validations' do
    it {
      TeachingPlan.any_instance.stub(:yearly?).and_return(true)
      expect(subject).to validate_presence_of(:year)
    }
    it {
      TeachingPlan.any_instance.stub(:yearly?).and_return(true)
      expect(subject).to validate_presence_of(:unity)
    }
    it {
      TeachingPlan.any_instance.stub(:yearly?).and_return(true)
      expect(subject).to validate_presence_of(:grade)
    }

    context 'when school term type is yearly' do
      subject { build(:teaching_plan, school_term_type: nil, school_term_type_step: nil) }

      it { expect(subject.school_term_type).to_not be_present  }
      it { expect(subject.school_term_type_step).to_not be_present  }
    end

    context 'when nested aee teaching plan detail is assigned' do
      it 'saves the detail together with the teaching plan' do
        TeachingPlan.any_instance.stub(:yearly?).and_return(true)

        subject.aee_teaching_plan_detail_attributes = {
          student_characteristics: 'Características do aluno',
          general_objectives: 'Objetivos gerais'
        }

        expect(subject.save).to eq(true)
        expect(subject.reload.aee_teaching_plan_detail).to be_present
        expect(subject.aee_teaching_plan_detail.student_characteristics).to eq('Características do aluno')
      end
    end

    context 'when grade is AEE' do
      it 'requires a student on plans that are not by knowledge area' do
        TeachingPlan.any_instance.stub(:yearly?).and_return(true)
        grade = build(:grade, description: 'AEE')
        subject.grade = grade
        subject.student = nil

        expect(subject).not_to be_valid
        expect(subject.errors[:student_id]).to be_present
      end

      it 'allows a blank student on knowledge area teaching plans' do
        TeachingPlan.any_instance.stub(:yearly?).and_return(true)
        grade = build(:grade, description: 'AEE')
        subject.grade = grade
        subject.student = nil
        KnowledgeAreaTeachingPlan.new(teaching_plan: subject)

        subject.valid?

        expect(subject.errors[:student_id]).to be_blank
      end
    end

    context 'when contents has no records assigneds' do
      it 'should validate if at leat one record is assigned' do
        TeachingPlan.any_instance.stub(:yearly?).and_return(true)

        subject = build(
          :teaching_plan,
          :without_contents,
          school_term_type: school_term_type,
          school_term_type_step: school_term_type_step
        )

        expect(subject).to_not be_valid
        expect(subject.errors.messages[:contents]).to include('Deve possuir pelo menos um conteúdo')
      end
    end
  end
end
